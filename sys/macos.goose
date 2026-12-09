namespace aukio_sys;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.os;

// The macOS backend: kqueue for descriptors and signals, and a `kevent` timeout with nanosecond resolution for
// timers. `EVFILT_TIMER` is not used: without `NOTE_CRITICAL` the system coalesces it (a 22 ms mean interval for a
// 16.7 ms period in the spike). Everything is a plain call into the system library, bound by name; no C source exists.
// The portable half is src/io/os.goose, which the backend reports to.

struct Timespec { sec: i64, nsec: i64 }

extern "aukio_libc" {
    fn memchr_raw(hay: const u8&, c: i32, n: u64) -> u64 = "memchr";
    fn memmove_raw(dst: u8&, src: const u8&, n: u64) -> u64 = "memmove";
    fn getpid() -> i32;
    fn kqueue() -> i32;
    fn kevent_change(kq: i32, changes: u8[64]&, nchanges: i32, events: u64, nevents: i32, timeout: u64) -> i32 = "kevent";
    fn kevent_wait(kq: i32, changes: u64, nchanges: i32, events: u8[8192]&, nevents: i32, timeout: Timespec&) -> i32 = "kevent";
    fn kevent_forever(kq: i32, changes: u64, nchanges: i32, events: u8[8192]&, nevents: i32, timeout: u64) -> i32 = "kevent";
    fn sigprocmask(how: i32, set: u8[128]&, old: u8[128]&) -> i32;
    fn sigprocmask_get(how: i32, set: u64, old: u8[128]&) -> i32 = "sigprocmask";
    fn signal(sig: i32, handler: u64) -> u64;
    fn sigpending(set: u8[128]&) -> i32;
    fn sigwait(set: u8[128]&, sig: i32&) -> i32;
    fn clock_gettime_nsec_np(id: i32) -> u64;
    fn __error() -> u64;
    fn peek_i32(dst: i32&, src: u64, n: u64) -> u64 = "memcpy";
    fn close(fd: i32) -> i32;
    fn socket(domain: i32, ty: i32, proto: i32) -> i32;
    fn bind(fd: i32, addr: u8[32]&, len: i32) -> i32;
    fn listen(fd: i32, backlog: i32) -> i32;
    fn accept(fd: i32, addr: u8[32]&, len: i32&) -> i32;
    fn connect(fd: i32, addr: u8[32]&, len: i32) -> i32;
    fn recv(fd: i32, buf: u8&, n: u64, flags: i32) -> i64;
    fn send(fd: i32, buf: const u8&, n: u64, flags: i32) -> i64;
    fn shutdown(fd: i32, how: i32) -> i32;
    fn setsockopt(fd: i32, level: i32, name: i32, val: i32&, len: i32) -> i32;
    fn getsockopt(fd: i32, level: i32, name: i32, val: i32&, len: i32&) -> i32;
    fn getsockname(fd: i32, addr: u8[32]&, len: i32&) -> i32;
    fn getpeername(fd: i32, addr: u8[32]&, len: i32&) -> i32;
    // `fcntl` is variadic and Goose cannot bind that (draft 11). One declaration serves every architecture: the third
    // argument sits in a register on x86-64 and in the same place as `p2` here, and Apple's arm64 convention reads a
    // variadic argument from the first stack slot, which `arg` fills. Called with the value in both `p2` and `arg`.
    fn fcntl_both(fd: i32, cmd: i32, p2: i64, p3: i64, p4: i64, p5: i64, p6: i64, p7: i64, arg: i64) -> i32 = "fcntl";
}

// kqueue filters and flags.
let EVFILT_READ:   i64 = -1;
let EVFILT_WRITE:  i64 = -2;
let EVFILT_SIGNAL: i64 = -6;
let EV_ADD:        i64 = 1;
let EV_DELETE:     i64 = 2;
let EV_ENABLE:     i64 = 4;
let EV_DISABLE:    i64 = 8;
let EV_CLEAR:      i64 = 32;
let EV_DISPATCH:   i64 = 128;
let EV_EOF:        i64 = 32768;
let EV_ERROR:      i64 = 16384;

var kq: i32 = -1;
// The signals a task waits for now, as the kernel's signal mask (bit signo - 1; macOS uses the low 32 bits).
var wanted: u64 = 0;
// Signals whose wait ended but that stay blocked until the next wait, so one that arrives while a task is between two
// waits stays pending for the next instead of being lost to the default action.
// Signals kqueue counted while no task waited for them: the next wait reports them. A window-size change is never
// held pending (its default action is to ignore it), so only kqueue's count keeps it.
var late:       u64      = 0;
var released:   u64      = 0;
var original:   u64      = 0;
var events_buf: u8[8192] = [0; 8192];
var change_buf: u8[64]   = [0; 64];
var mask_buf:   u8[128]  = [0; 128];
var old_buf:    u8[128]  = [0; 128];

fn errno() -> i32 {
    var e: i32 = -1;
    peek_i32(e, __error(), 4);
    return e;
}

fn put_le(b: u8[64]&, off: i64, v: u64, n: i64) { for i in n { b[off + i] = ((v >> (8 * i)) & 255) as! u8; } }
fn get_le(b: u8[8192]&, off: i64, n: i64) -> u64 { var v: u64 = 0; for i in n { v = v | ((b[off + i] as u64) << (8 * i)); } return v; }

// Writes the change at `slot` of the change buffer: a struct kevent of 32 bytes.
fn put_change(slot: i64, ident: u64, filter: i64, flags: i64, udata: u64) {
    let at = slot * 32;
    put_le(change_buf, at, ident, 8);
    put_le(change_buf, at + 8, (65536 + filter) as u64, 2);
    put_le(change_buf, at + 10, flags as u64, 2);
    put_le(change_buf, at + 12, 0, 4);
    put_le(change_buf, at + 16, 0, 8);
    put_le(change_buf, at + 24, udata, 8);
}

fn apply(n: i32) -> i32 { return kevent_change(kq, change_buf, n, 0, 0, 0); }

fn get64mask(b: u8[128]&) -> u64 {
    var v: u64 = 0;
    for i in 8 { v = v | ((b[i] as u64) << (8 * i)); }
    return v;
}

var pend_buf: u8[128] = [0; 128];

fn get_le_mask(b: u8[128]&) -> u64 {
    var v: u64 = 0;
    for i in 8 { v = v | ((b[i] as u64) << (8 * i)); }
    return v;
}

fn put64mask(b: u8[128]&, v: u64) {
    for i in 128 { b[i] = 0; }
    for i in 8 { b[i] = ((v >> (8 * i)) & 255) as! u8; }
}

// The operating system this backend is for.
fn os() -> const u8[:] { return "macos"; }

// The process id, read through the system library.
fn process_id() -> i64 { return getpid(); }

// Monotonic nanoseconds (the uptime clock, which does not count sleep).
fn clock_ns() -> i64 { return clock_gettime_nsec_np(8) as i64; }

// Starts the backend: makes the kqueue, ignores SIGPIPE (a write to a closed pipe returns an error instead of killing
// the program) and notes the signal mask the process started with.
fn init() {
    kq = kqueue();
    aukio::detail_require(kq >= 0, "aukio: kqueue failed");
    signal(13, 1);
    sigprocmask_get(1, 0, old_buf);
    original = get64mask(old_buf);
    fcntl_self_test();
}

// Copies out the signal mask the process had when the backend started.
fn original_signal_mask(out: u8[128]&) { put64mask(out, original); }

// ---- descriptors ----

// Registers a watched descriptor, disarmed, which also checks that kqueue accepts it. 0 on success, 2 when kqueue
// refuses it (a descriptor opened from /dev/tty, EINVAL: use the terminal's own descriptor, fd 0), or the negative errno.
fn source_add(fd: i64, handle: u64) -> i32 {
    put_change(0, fd as u64, EVFILT_READ, EV_ADD | EV_DISABLE | EV_DISPATCH, handle);
    if apply(1) == 0 { return 0; }
    let e = errno();
    if e == 22 { return 2; }
    return -e;
}

// Arms the descriptor, one-shot (a report disables it) and level triggered, for the directions a task waits on.
fn source_arm(fd: i64, handle: u64, reading: bool, writing: bool) {
    var n: i32 = 0;
    if reading { put_change(n, fd as u64, EVFILT_READ, EV_ADD | EV_ENABLE | EV_DISPATCH, handle); n += 1; }
    if writing { put_change(n, fd as u64, EVFILT_WRITE, EV_ADD | EV_ENABLE | EV_DISPATCH, handle); n += 1; }
    if n > 0 { apply(n); }
}

// Removes the descriptor from the kqueue. The descriptor stays open.
fn source_remove(fd: i64) {
    put_change(0, fd as u64, EVFILT_READ, EV_DELETE, 0);
    apply(1);
    put_change(0, fd as u64, EVFILT_WRITE, EV_DELETE, 0);
    apply(1);
}

// There is no console handle on Unix.
fn console_handle() -> i64 { return -1; }

// ---- signals ----

fn signal_bit(signo: i32) -> u64 { return (1 as u64) << ((signo - 1) as u64); }

// A task starts waiting for `signo`: block it, so it cannot act while we wait, and have kqueue report it. kqueue
// records every delivery attempt, blocked or not, once the signal is registered.
fn signal_begin(signo: i32) {
    wanted = wanted | signal_bit(signo);
    released = released & ~signal_bit(signo);
    put64mask(mask_buf, signal_bit(signo));
    sigprocmask(1, mask_buf, old_buf);
    put_change(0, signo as u64, EVFILT_SIGNAL, EV_ADD | EV_CLEAR, 0);
    apply(1);
}

// The wait ended: stop waiting and unblock the signal, unless the process had it blocked to begin with.
fn signal_end(signo: i32) {
    wanted = wanted & ~signal_bit(signo);
    // The kqueue registration stays: a signal that arrives before the next wait (a window size change is never held
    // pending, as the default action ignores it) is still counted, and `late` reports it to the next wait.
    // The report did not consume the blocked signal: take it now, so the next wait does not find it pending and report
    // the same delivery twice.
    sigpending(pend_buf);
    if get_le_mask(pend_buf) & signal_bit(signo) != 0 {
        put64mask(mask_buf, signal_bit(signo));
        var got: i32 = 0;
        sigwait(mask_buf, got);
    }
    released = released | signal_bit(signo);
}

// Unblocks the signals whose wait ended and that nothing waits for again, except those the process had blocked to
// begin with. Called as a wait starts.
fn settle_signals() {
    let free = released & ~wanted & ~original;
    released = 0;
    if free == 0 { return; }
    put64mask(mask_buf, free);
    sigprocmask(2, mask_buf, old_buf);
}

// The window-size signal reports a resize.
fn resize_signal() -> i32 { return 28; }

// Nothing to prepare for a resize wait: the signal does the work.
fn resize_begin() {}

// A task stopped waiting for a resize: nothing to release.
fn resize_end() {}

// ---- waiting ----

// Waits until the clock reads `until` (an absolute reading of `clock_ns`; any reading in the past polls without
// waiting; NO_DEADLINE waits for ever) or until a descriptor or signal reports something, and reports what it found.
// `kevent` takes its timeout as a `timespec`, so the wait ends on the nanosecond.
fn wait(until: i64) {
    settle_signals();
    var n: i32 = 0;
    if late & wanted != 0 {
        // Report the signals that arrived between two waits first, and do not sleep: there is already something to run.
        let now = late & wanted;
        late = late & ~wanted;
        for signo in 64 {
            if now & signal_bit((signo + 1) as i32) != 0 { aukio::detail_os_signal((signo + 1) as i32); }
        }
        var zero = Timespec { 0, 0 };
        n = kevent_wait(kq, 0, 0, events_buf, 256, zero);
    } else if until == aukio::NO_DEADLINE {
        n = kevent_forever(kq, 0, 0, events_buf, 256, 0);
    } else {
        var d = until - clock_ns();
        if d < 0 { d = 0; }
        var ts = Timespec { d / 1000000000, d % 1000000000 };
        n = kevent_wait(kq, 0, 0, events_buf, 256, ts);
    }
    if n <= 0 { return; }
    for k in n {
        let at = (k as i64) * 32;
        let ident = get_le(events_buf, at, 8);
        let filter = get_le(events_buf, at + 8, 2) as i64;
        let flags = get_le(events_buf, at + 10, 2) as i64;
        let udata = get_le(events_buf, at + 24, 8);
        if filter == 65530 {
            let bit = signal_bit(ident as i32);
            if wanted & bit != 0 { aukio::detail_os_signal(ident as i32); } else { late = late | bit; }
        } else {
            var bits: u8 = 0;
            if filter == 65535 {
                bits = aukio::detail_READABLE;
                if flags & EV_EOF != 0 { bits = bits | aukio::detail_READ_CLOSED; }
            } else {
                bits = aukio::detail_WRITABLE;
                if flags & EV_EOF != 0 { bits = bits | aukio::detail_WRITE_CLOSED; }
            }
            if flags & EV_ERROR != 0 { bits = bits | aukio::detail_FAILED; }
            aukio::detail_os_event(udata, bits);
        }
    }
}

// ---- sockets ----
//
// The socket calls return what they found as one number: zero or more for success (a descriptor or a byte count),
// -1 when the call would block or is in progress, and -(1000 + errno) for an error. `EINTR` is retried here.

let AGAIN: i64 = -1;

var addr_buf: u8[32] = [0; 32];
var addr_len: i32    = 0;
var opt_val:  i32    = 0;
var opt_len:  i32    = 0;

fn failure(e: i32) -> i64 { return -1000 - (e as i64); }

// True for the errno values that mean "not yet": the call would block, or a connect is under way.
fn pending(e: i32) -> bool { return e == 35 || e == 36; }

// The error a failed call reports, by errno.
fn err_of(e: i32) -> aukio::Err {
    if e == 54 || e == 53 { return aukio::Err.Reset; }
    if e == 32 || e == 57 { return aukio::Err.Closed; }
    if e == 61 { return aukio::Err.Refused; }
    if e == 60 { return aukio::Err.TimedOut; }
    if e == 48 { return aukio::Err.AddrInUse; }
    if e == 49 { return aukio::Err.AddrNotAvailable; }
    if e == 13 || e == 1 { return aukio::Err.PermissionDenied; }
    if e == 24 || e == 23 || e == 55 || e == 12 { return aukio::Err.TooManyFiles; }
    if e == 22 { return aukio::Err.Invalid; }
    return aukio::Err.Os { e };
}

// True for the errno values `accept` reports about the one connection that failed, not about the listener.
fn accept_retry(e: i32) -> bool {
    return e == 53 || e == 100 || e == 50 || e == 51 || e == 42 || e == 64 || e == 65 || e == 102;
}

// Sets `O_NONBLOCK` and `FD_CLOEXEC`: macOS has no `SOCK_NONBLOCK` and no `accept4`.
fn make_nonblocking(fd: i32) {
    let flags = fcntl_both(fd, 3, 0, 0, 0, 0, 0, 0, 0);
    let want = (flags | 4) as i64;
    fcntl_both(fd, 4, want, 0, 0, 0, 0, 0, want);
    fcntl_both(fd, 2, 1, 0, 0, 0, 0, 0, 1);
}

// A wrong binding of the variadic `fcntl` can seem to work by luck, so every build sets the two flags on a scratch
// socket and reads them back before any real socket exists.
fn fcntl_self_test() {
    let fd = socket(2, 1, 0);
    aukio::detail_require(fd >= 0, "aukio: socket failed in the fcntl self test");
    make_nonblocking(fd);
    let flags = fcntl_both(fd, 3, 0, 0, 0, 0, 0, 0, 0);
    let fdflags = fcntl_both(fd, 1, 0, 0, 0, 0, 0, 0, 0);
    close(fd);
    aukio::detail_require(flags >= 0 && (flags & 4) != 0 && fdflags >= 0 && (fdflags & 1) != 0,
                          "aukio: the fcntl binding did not set O_NONBLOCK and FD_CLOEXEC; this machine needs a different declaration");
}

// Writes the address into `buf` as a BSD `sockaddr_in` or `sockaddr_in6` (a length byte first) and returns its length.
fn fill_addr(buf: u8[32]&, v6: bool, ip: u8[16]&, port: i64) -> i32 {
    for i in 32 { buf[i] = 0; }
    buf[2] = ((port >> 8) & 255) as! u8;
    buf[3] = (port & 255) as! u8;
    if !v6 {
        buf[0] = 16;
        buf[1] = 2;
        for i in 4 { buf[4 + i] = ip[i]; }
        return 16;
    }
    buf[0] = 28;
    buf[1] = 30;
    for i in 16 { buf[8 + i] = ip[i]; }
    return 28;
}

// Reads a BSD `sockaddr_in` or `sockaddr_in6` back.
fn read_addr(buf: u8[32]&, ip: u8[16]&, port: i64&, v6: bool&) {
    for i in 16 { ip[i] = 0; }
    port = ((buf[2] as i64) << 8) | buf[3];
    v6 = buf[1] == 30;
    if v6 {
        for i in 16 { ip[i] = buf[8 + i]; }
    } else {
        for i in 4 { ip[i] = buf[4 + i]; }
    }
}

fn set_opt(fd: i32, level: i32, name: i32, value: i32) -> i32 {
    opt_val = value;
    return setsockopt(fd, level, name, opt_val, 4);
}

// A new nonblocking, close-on-exec TCP socket that does not raise SIGPIPE.
fn sock_open(v6: bool) -> i64 {
    var family: i32 = 2;
    if v6 { family = 30; }
    let fd = socket(family, 1, 0);
    if fd < 0 { return failure(errno()); }
    make_nonblocking(fd);
    set_opt(fd, 65535, 4130, 1);
    return fd;
}

// Prepares a fresh socket as a listener: address reuse, `IPV6_V6ONLY` set explicitly, an optional `SO_REUSEPORT`, then
// bind and listen. Zero, or the failure.
fn sock_listen(fd: i64, v6: bool, ip: u8[16]&, port: i64, backlog: i64, reuse_port: bool) -> i64 {
    let f = fd as i32;
    set_opt(f, 65535, 4, 1);
    if reuse_port { set_opt(f, 65535, 512, 1); }
    if v6 { set_opt(f, 41, 27, 1); }
    let len = fill_addr(addr_buf, v6, ip, port);
    if bind(f, addr_buf, len) < 0 { return failure(errno()); }
    if listen(f, backlog as i32) < 0 { return failure(errno()); }
    return 0;
}

// Starts a connection: zero when it completed at once, -1 while it is in progress, or the failure.
fn sock_connect(fd: i64, v6: bool, ip: u8[16]&, port: i64) -> i64 {
    let len = fill_addr(addr_buf, v6, ip, port);
    loop {
        if connect(fd as i32, addr_buf, len) == 0 { return 0; }
        let e = errno();
        if e == 4 { continue; }
        if pending(e) { return AGAIN; }
        return failure(e);
    }
}

// Tells the reactor about the socket: read and write reports, each cleared when reported (`EV_CLEAR`, the edge
// triggered form), in one change list. Zero, or the failure.
fn sock_register(fd: i64, handle: u64) -> i64 {
    put_change(0, fd as u64, EVFILT_READ, EV_ADD | EV_CLEAR, handle);
    put_change(1, fd as u64, EVFILT_WRITE, EV_ADD | EV_CLEAR, handle);
    if apply(2) == 0 { return 0; }
    return failure(errno());
}

// Closing the descriptor removes its events from the kqueue, so there is nothing to undo.
fn sock_unregister(fd: i64) {}

// Accepts one connection and makes it nonblocking, close-on-exec and free of SIGPIPE; returns the descriptor, -1 when
// none is waiting, or the failure.
fn sock_accept(fd: i64, ip: u8[16]&, port: i64&, v6: bool&) -> i64 {
    loop {
        addr_len = 32;
        let r = accept(fd as i32, addr_buf, addr_len);
        if r >= 0 {
            read_addr(addr_buf, ip, port, v6);
            make_nonblocking(r);
            set_opt(r, 65535, 4130, 1);
            return r;
        }
        let e = errno();
        if e == 4 { continue; }
        if pending(e) { return AGAIN; }
        return failure(e);
    }
}

// Reads up to `n` bytes: the count (0 at end of file), -1 when nothing can be read yet, or the failure.
fn sock_recv(fd: i64, buf: u8&, n: i64) -> i64 {
    loop {
        let r = recv(fd as i32, buf, n as u64, 0);
        if r >= 0 { return r; }
        let e = errno();
        if e == 4 { continue; }
        if pending(e) { return AGAIN; }
        return failure(e);
    }
}

// Looks at up to `n` bytes without taking them: the count (0 at end of file), -1 when there are none yet, or the failure.
fn sock_peek(fd: i64, buf: u8&, n: i64) -> i64 {
    loop {
        let r = recv(fd as i32, buf, n as u64, 2);
        if r >= 0 { return r; }
        let e = errno();
        if e == 4 { continue; }
        if pending(e) { return AGAIN; }
        return failure(e);
    }
}

// Writes up to `n` bytes: the count, -1 when the buffer is full, or the failure.
fn sock_send(fd: i64, buf: const u8&, n: i64) -> i64 {
    loop {
        let r = send(fd as i32, buf, n as u64, 0);
        if r >= 0 { return r; }
        let e = errno();
        if e == 4 { continue; }
        if pending(e) { return AGAIN; }
        return failure(e);
    }
}

// Shuts down the writing half: the peer reads what was sent, then end of file.
fn sock_shutdown_write(fd: i64) { shutdown(fd as i32, 1); }

// Closes the descriptor. `close` is never retried on `EINTR`.
fn sock_close(fd: i64) { close(fd as i32); }

// The error a connection attempt left on the socket, or 0.
fn sock_so_error(fd: i64) -> i32 {
    opt_val = 0;
    opt_len = 4;
    if getsockopt(fd as i32, 65535, 4103, opt_val, opt_len) < 0 { return errno(); }
    return opt_val;
}

// Turns Nagle's algorithm off or on. Zero, or the failure.
fn sock_nodelay(fd: i64, on: bool) -> i64 {
    var v: i32 = 0;
    if on { v = 1; }
    if set_opt(fd as i32, 6, 1, v) < 0 { return failure(errno()); }
    return 0;
}

// The local or the peer address of the socket. Zero, or the failure.
fn sock_name(fd: i64, peer: bool, ip: u8[16]&, port: i64&, v6: bool&) -> i64 {
    addr_len = 32;
    var r = 0;
    if peer { r = getpeername(fd as i32, addr_buf, addr_len); } else { r = getsockname(fd as i32, addr_buf, addr_len); }
    if r < 0 { return failure(errno()); }
    read_addr(addr_buf, ip, port, v6);
    return 0;
}

// Copies `n` bytes from `src` to `dst`, which may overlap: the C library's memmove (RtlMoveMemory on Windows). Goose has
// no bulk copy, and a byte loop costs about ten instructions a byte (draft 71).
fn copy(dst: u8&, src: const u8&, n: i64) { memmove_raw(dst, src, n as u64); }

// Whether `find` is bound to the C library's memchr.
let HAS_MEMCHR: bool = true;

// The index, counted from `base`, of the first `c` in the `n` bytes that begin at `start`, or -1. The C
// library's memchr returns an address, so the index is its difference to the address of `base`, which memchr gives back
// for a match at index 0 (`first` is the byte there).
fn find(base: const u8&, first: u8, start: const u8&, c: u8, n: i64) -> i64 {
    let b = memchr_raw(base, first, 1);
    let p = memchr_raw(start, c, n as u64);
    if p == 0 { return -1; }
    return (p - b) as i64;
}
