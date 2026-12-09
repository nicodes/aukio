namespace aukio_sys;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.os;

// The Linux backend: epoll for descriptors, one timerfd re-armed to the exact earliest deadline for timers, and one
// signalfd for the signals a task waits on. Everything is a plain call into the C library, bound by name; no C source
// exists. The portable half is src/io/os.goose, which the backend reports to.

struct Itimerspec { isec: i64, insec: i64, vsec: i64, vnsec: i64 }

extern "aukio_libc" {
    fn memchr_raw(hay: const u8&, c: i32, n: u64) -> u64 = "memchr";
    fn memmove_raw(dst: u8&, src: const u8&, n: u64) -> u64 = "memmove";
    fn getpid() -> i32;
    fn uname(buf: u8[1600]&) -> i32;
    fn epoll_create1(flags: i32) -> i32;
    fn epoll_ctl(ep: i32, op: i32, fd: i32, ev: u8[16]&) -> i32;
    fn epoll_ctl_null(ep: i32, op: i32, fd: i32, ev: u64) -> i32 = "epoll_ctl";
    fn epoll_wait(ep: i32, buf: u8[4096]&, maxev: i32, timeout: i32) -> i32;
    // `epoll_pwait2` has no wrapper in older C libraries, so it is the raw system call (number 441 on x86-64 and
    // arm64 alike). The binding is fixed-arity where `syscall` is variadic, which works on both Linux ABIs (draft 11).
    fn pwait2(nr: i64, ep: i64, buf: u8[4096]&, maxev: i64, ts: i64[2]&, mask: i64, size: i64) -> i64 = "syscall";
    fn pwait2_forever(nr: i64, ep: i64, buf: u8[4096]&, maxev: i64, ts: i64, mask: i64, size: i64) -> i64 = "syscall";
    fn timerfd_create(clock: i32, flags: i32) -> i32;
    fn timerfd_settime(fd: i32, flags: i32, new_value: Itimerspec&, old: u64) -> i32;
    fn signalfd(fd: i32, mask: u8[128]&, flags: i32) -> i32;
    fn sigprocmask(how: i32, set: u8[128]&, old: u8[128]&) -> i32;
    fn sigprocmask_get(how: i32, set: u64, old: u8[128]&) -> i32 = "sigprocmask";
    fn signal(sig: i32, handler: u64) -> u64;
    fn read(fd: i32, buf: u8[128]&, n: u64) -> i64;
    fn close(fd: i32) -> i32;
    fn clock_gettime(id: i32, ts: i64[2]&) -> i32;
    fn __errno_location() -> u64;
    fn peek_i32(dst: i32&, src: u64, n: u64) -> u64 = "memcpy";
    fn socket(domain: i32, ty: i32, proto: i32) -> i32;
    fn bind(fd: i32, addr: u8[32]&, len: i32) -> i32;
    fn listen(fd: i32, backlog: i32) -> i32;
    fn accept4(fd: i32, addr: u8[32]&, len: i32&, flags: i32) -> i32;
    fn connect(fd: i32, addr: u8[32]&, len: i32) -> i32;
    fn recv(fd: i32, buf: u8&, n: u64, flags: i32) -> i64;
    fn send(fd: i32, buf: const u8&, n: u64, flags: i32) -> i64;
    fn shutdown(fd: i32, how: i32) -> i32;
    fn setsockopt(fd: i32, level: i32, name: i32, val: i32&, len: i32) -> i32;
    fn getsockopt(fd: i32, level: i32, name: i32, val: i32&, len: i32&) -> i32;
    fn getsockname(fd: i32, addr: u8[32]&, len: i32&) -> i32;
    fn getpeername(fd: i32, addr: u8[32]&, len: i32&) -> i32;
}

let EPOLLIN:      u32 = 1;
let EPOLLOUT:     u32 = 4;
let EPOLLERR:     u32 = 8;
let EPOLLHUP:     u32 = 16;
let EPOLLRDHUP:   u32 = 8192;
let EPOLLONESHOT: u32 = 1073741824;
let EPOLLET:      u32 = 2147483648;

var ep:        i32 = -1;
var timer_fd:  i32 = -1;
var signal_fd: i32 = -1;
// Bytes per epoll_event and the offset of its data: 12 and 4 on x86-64 (packed), 16 and 8 elsewhere.
var record:   i64 = 12;
var data_off: i64 = 4;
// True while `epoll_pwait2` works: one system call per wait, ending exactly on the deadline. Cleared when the kernel
// answers ENOSYS (before Linux 5.11, or a sandbox that filters it), and the timerfd path below takes over.
var use_pwait2: bool = true;
// The deadline the timerfd is armed for, 0 when it is disarmed.
var armed_for: i64 = 0;
// The signals a task waits for now, as the kernel's signal mask (bit signo - 1).
var wanted: u64 = 0;
// Signals whose wait ended but that stay blocked until the next wait, so one that arrives while a task is between two
// waits stays pending for the next instead of being lost to the default action.
var released:   u64      = 0;
var events_buf: u8[4096] = [0; 4096];
var info_buf:   u8[128]  = [0; 128];
var mask_buf:   u8[128]  = [0; 128];
var original:   u64      = 0;

fn errno() -> i32 {
    var e: i32 = -1;
    peek_i32(e, __errno_location(), 4);
    return e;
}

fn put32(b: u8[16]&, off: i64, v: u32) { for i in 4 { b[off + i] = ((v >> (8 * i)) & 255) as! u8; } }
fn put64(b: u8[16]&, off: i64, v: u64) { for i in 8 { b[off + i] = ((v >> (8 * i)) & 255) as! u8; } }
fn get32(b: u8[4096]&, off: i64) -> u32 { var v: u32 = 0; for i in 4 { v = v | ((b[off + i] as u32) << (8 * i)); } return v; }
fn get64(b: u8[4096]&, off: i64) -> u64 { var v: u64 = 0; for i in 8 { v = v | ((b[off + i] as u64) << (8 * i)); } return v; }

fn ctl(op: i32, fd: i32, events: u32, data: u64) -> i32 {
    var ev: u8[16] = [0; 16];
    put32(ev, 0, events);
    put64(ev, data_off, data);
    return epoll_ctl(ep, op, fd, ev);
}

// The operating system this backend is for.
fn os() -> const u8[:] { return "linux"; }

// The process id; reads the operating system library, so the platform test can tell which backend was bound.
fn process_id() -> i64 { return getpid(); }

// Monotonic nanoseconds. The same clock the timerfd counts, so a deadline converts without error.
fn clock_ns() -> i64 {
    var ts: i64[2] = [0, 0];
    clock_gettime(1, ts);
    return ts[0] * 1000000000 + ts[1];
}

// Starts the backend: picks the epoll_event layout from the machine name, makes the epoll set and the timerfd,
// ignores SIGPIPE (a write to a closed pipe returns an error instead of killing the program) and notes the signal
// mask the process started with.
fn init() {
    var u: u8[1600] = [0; 1600];
    uname(u);
    // utsname fields are 65 bytes each; the machine name is the fifth.
    let m = u[260];
    if m == 120 || m == 105 { record = 12; data_off = 4; } else { record = 16; data_off = 8; }
    ep = epoll_create1(524288);
    aukio::detail_require(ep >= 0, "aukio: epoll_create1 failed");
    timer_fd = timerfd_create(1, 526336);
    aukio::detail_require(timer_fd >= 0, "aukio: timerfd_create failed");
    ctl(1, timer_fd, EPOLLIN, 0);
    signal(13, 1);
    sigprocmask_get(0, 0, mask_buf);
    original = get64mask(mask_buf);
}

fn get64mask(b: u8[128]&) -> u64 {
    var v: u64 = 0;
    for i in 8 { v = v | ((b[i] as u64) << (8 * i)); }
    return v;
}

fn put64mask(b: u8[128]&, v: u64) {
    for i in 128 { b[i] = 0; }
    for i in 8 { b[i] = ((v >> (8 * i)) & 255) as! u8; }
}

// Copies out the signal mask the process had when the backend started.
fn original_signal_mask(out: u8[128]&) {
    put64mask(out, original);
}

// ---- descriptors ----

// Registers a watched descriptor, disarmed. 0 on success, 1 when epoll refuses it with EPERM (a regular file: always
// ready), 2 when it is already watched, or the negative errno.
fn source_add(fd: i64, handle: u64) -> i32 {
    let r = ctl(1, fd as i32, EPOLLONESHOT, handle);
    if r == 0 { return 0; }
    let e = errno();
    if e == 1 { return 1; }
    if e == 17 { return 2; }
    return -e;
}

// Arms the descriptor, one-shot and level triggered, for the directions a task waits on.
fn source_arm(fd: i64, handle: u64, reading: bool, writing: bool) {
    var events = EPOLLONESHOT;
    if reading { events = events | EPOLLIN | EPOLLRDHUP; }
    if writing { events = events | EPOLLOUT; }
    ctl(3, fd as i32, events, handle);
}

// Removes the descriptor from the epoll set. The descriptor stays open.
fn source_remove(fd: i64) {
    epoll_ctl_null(ep, 2, fd as i32, 0);
}

// There is no console handle on Unix.
fn console_handle() -> i64 { return -1; }

// ---- signals ----

fn signal_bit(signo: i32) -> u64 { return (1 as u64) << ((signo - 1) as u64); }

// Makes the signalfd report exactly the signals in `wanted`.
fn update_signalfd() {
    put64mask(mask_buf, wanted);
    if signal_fd < 0 {
        signal_fd = signalfd(-1, mask_buf, 526336);
        aukio::detail_require(signal_fd >= 0, "aukio: signalfd failed");
        ctl(1, signal_fd, EPOLLIN, 1);
    } else {
        signalfd(signal_fd, mask_buf, 526336);
    }
}

// A task starts waiting for `signo`: block it so it stays pending for the signalfd instead of acting, and report it.
fn signal_begin(signo: i32) {
    wanted = wanted | signal_bit(signo);
    released = released & ~signal_bit(signo);
    put64mask(mask_buf, signal_bit(signo));
    sigprocmask(0, mask_buf, info_buf);
    update_signalfd();
}

// The wait ended: stop reporting the signal and unblock it, unless the process had it blocked to begin with.
fn signal_end(signo: i32) {
    wanted = wanted & ~signal_bit(signo);
    update_signalfd();
    released = released | signal_bit(signo);
}

// Unblocks the signals whose wait ended and that nothing waits for again, except those the process had blocked to
// begin with. Called as a wait starts.
fn settle_signals() {
    let free = released & ~wanted & ~original;
    released = 0;
    if free == 0 { return; }
    put64mask(mask_buf, free);
    sigprocmask(1, mask_buf, info_buf);
}

// The window-size signal reports a resize.
fn resize_signal() -> i32 { return 28; }

// Nothing to prepare for a resize wait: the signal does the work.
fn resize_begin() {}

// A task stopped waiting for a resize: nothing to release.
fn resize_end() {}

// ---- waiting ----

// Arms the timerfd for the absolute clock reading `until`, or disarms it for 0, unless it is armed that way already.
fn arm_timer(until: i64) {
    if until == armed_for { return; }
    armed_for = until;
    var spec = Itimerspec { 0, 0, until / 1000000000, until % 1000000000 };
    if until == 0 { spec = Itimerspec { 0, 0, 0, 0 }; }
    timerfd_settime(timer_fd, 1, spec, 0);
}

// Waits until the clock reads `until` (an absolute reading of `clock_ns`; any reading in the past polls without
// waiting; NO_DEADLINE waits for ever) or until a descriptor or signal reports something, and reports what it found.
fn wait(until: i64) {
    settle_signals();
    var n: i64 = -1;
    if use_pwait2 {
        if until == aukio::NO_DEADLINE {
            n = pwait2_forever(441, ep, events_buf, 256, 0, 0, 0);
        } else {
            var left = until - clock_ns();
            if left < 0 { left = 0; }
            var ts: i64[2] = [left / 1000000000, left % 1000000000];
            n = pwait2(441, ep, events_buf, 256, ts, 0, 0);
        }
        if n < 0 && errno() == 38 {
            use_pwait2 = false;
            n = -2;
        }
    }
    if !use_pwait2 {
        var timeout: i32 = -1;
        if until != aukio::NO_DEADLINE && until <= clock_ns() {
            timeout = 0;
        } else if until == aukio::NO_DEADLINE {
            arm_timer(0);
        } else {
            arm_timer(until);
        }
        n = epoll_wait(ep, events_buf, 256, timeout);
    }
    if n <= 0 { return; }
    for k in n as i64 {
        let ev = get32(events_buf, k * record);
        let data = get64(events_buf, k * record + data_off);
        if data == 0 {
            // The timerfd fired; clear it so it does not report again.
            read(timer_fd, info_buf, 8);
            armed_for = 0;
        } else if data == 1 {
            drain_signals();
        } else {
            var bits: u8 = 0;
            if ev & EPOLLIN != 0 { bits = bits | aukio::detail_READABLE; }
            if ev & EPOLLOUT != 0 { bits = bits | aukio::detail_WRITABLE; }
            if ev & (EPOLLRDHUP | EPOLLHUP) != 0 { bits = bits | aukio::detail_READ_CLOSED | aukio::detail_READABLE; }
            if ev & EPOLLHUP != 0 { bits = bits | aukio::detail_WRITE_CLOSED; }
            if ev & EPOLLERR != 0 { bits = bits | aukio::detail_FAILED; }
            aukio::detail_os_event(data, bits);
        }
    }
}

// Reads every pending signal from the signalfd and reports each one.
fn drain_signals() {
    loop {
        let r = read(signal_fd, info_buf, 128);
        if r < 128 { return; }
        let low = info_buf[0] as i32;
        let high = info_buf[1] as i32;
        let signo = low | (high << 8);
        aukio::detail_os_signal(signo);
    }
}

// ---- sockets ----
//
// The socket calls return what they found as one number: zero or more for success (a descriptor or a byte count),
// -1 when the call would block or is in progress, and -(1000 + errno) for an error. `EINTR` is retried here.

let AGAIN: i64 = -1;

fn failure(e: i32) -> i64 { return -1000 - (e as i64); }

// True for the errno values that mean "not yet": the call would block, or a connect is under way.
fn pending(e: i32) -> bool { return e == 11 || e == 115; }

// The error a failed call reports, by errno.
fn err_of(e: i32) -> aukio::Err {
    if e == 104 || e == 103 { return aukio::Err.Reset; }
    if e == 32 || e == 107 { return aukio::Err.Closed; }
    if e == 111 { return aukio::Err.Refused; }
    if e == 110 { return aukio::Err.TimedOut; }
    if e == 98 { return aukio::Err.AddrInUse; }
    if e == 99 { return aukio::Err.AddrNotAvailable; }
    if e == 13 || e == 1 { return aukio::Err.PermissionDenied; }
    if e == 24 || e == 23 || e == 105 || e == 12 { return aukio::Err.TooManyFiles; }
    if e == 22 { return aukio::Err.Invalid; }
    return aukio::Err.Os { e };
}

// True for the errno values `accept` reports about the one connection that failed, not about the listener: the next
// call may succeed, so the caller tries again.
fn accept_retry(e: i32) -> bool {
    return e == 103 || e == 71 || e == 100 || e == 64 || e == 92 || e == 112 || e == 113 || e == 95 || e == 101;
}

// Writes the address into `buf` as a `sockaddr_in` or `sockaddr_in6` and returns its length.
fn fill_addr(buf: u8[32]&, v6: bool, ip: u8[16]&, port: i64) -> i32 {
    for i in 32 { buf[i] = 0; }
    buf[2] = ((port >> 8) & 255) as! u8;
    buf[3] = (port & 255) as! u8;
    if !v6 {
        buf[0] = 2;
        for i in 4 { buf[4 + i] = ip[i]; }
        return 16;
    }
    buf[0] = 10;
    for i in 16 { buf[8 + i] = ip[i]; }
    return 28;
}

// Reads a `sockaddr_in` or `sockaddr_in6` back.
fn read_addr(buf: u8[32]&, ip: u8[16]&, port: i64&, v6: bool&) {
    for i in 16 { ip[i] = 0; }
    port = ((buf[2] as i64) << 8) | buf[3];
    v6 = buf[0] == 10;
    if v6 {
        for i in 16 { ip[i] = buf[8 + i]; }
    } else {
        for i in 4 { ip[i] = buf[4 + i]; }
    }
}

var addr_buf: u8[32] = [0; 32];
var addr_len: i32    = 0;
var opt_val:  i32    = 0;
var opt_len:  i32    = 0;

fn set_opt(fd: i32, level: i32, name: i32, value: i32) -> i32 {
    opt_val = value;
    return setsockopt(fd, level, name, opt_val, 4);
}

// A new nonblocking, close-on-exec TCP socket.
fn sock_open(v6: bool) -> i64 {
    var family: i32 = 2;
    if v6 { family = 10; }
    let fd = socket(family, 1 | 2048 | 524288, 0);
    if fd < 0 { return failure(errno()); }
    return fd;
}

// Prepares a fresh socket as a listener: address reuse (Unix only), `IPV6_V6ONLY` set explicitly, an optional
// `SO_REUSEPORT`, then bind and listen. Zero, or the failure.
fn sock_listen(fd: i64, v6: bool, ip: u8[16]&, port: i64, backlog: i64, reuse_port: bool) -> i64 {
    let f = fd as i32;
    set_opt(f, 1, 2, 1);
    if reuse_port { set_opt(f, 1, 15, 1); }
    if v6 { set_opt(f, 41, 26, 1); }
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

// Tells the reactor about the socket: reports are edge triggered and cover reading, writing, a peer's shutdown and
// errors. Zero, or the failure.
fn sock_register(fd: i64, handle: u64) -> i64 {
    if ctl(1, fd as i32, EPOLLIN | EPOLLOUT | EPOLLRDHUP | EPOLLET, handle) == 0 { return 0; }
    return failure(errno());
}

// Takes the socket out of the reactor: its epoll item belongs to the open file, so it would outlive a closed
// descriptor that was duplicated elsewhere.
fn sock_unregister(fd: i64) {
    epoll_ctl_null(ep, 2, fd as i32, 0);
}

// Accepts one connection as a nonblocking, close-on-exec descriptor, and returns it, -1 when none is waiting, or the
// failure.
fn sock_accept(fd: i64, ip: u8[16]&, port: i64&, v6: bool&) -> i64 {
    loop {
        addr_len = 32;
        let r = accept4(fd as i32, addr_buf, addr_len, 2048 | 524288);
        if r >= 0 {
            read_addr(addr_buf, ip, port, v6);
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

// Writes up to `n` bytes without raising SIGPIPE: the count, -1 when the buffer is full, or the failure.
fn sock_send(fd: i64, buf: const u8&, n: i64) -> i64 {
    loop {
        let r = send(fd as i32, buf, n as u64, 16384);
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
    if getsockopt(fd as i32, 1, 4, opt_val, opt_len) < 0 { return errno(); }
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
