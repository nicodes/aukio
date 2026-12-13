namespace aukio_sys;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.os;

// The macOS backend: kqueue for descriptors, signals and child exits, `posix_spawn` for children, and a `kevent`
// timeout with nanosecond resolution for timers. `EVFILT_TIMER` is not used: without `NOTE_CRITICAL` the system coalesces it (a 22 ms mean interval for a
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
    // Child processes. `posix_spawnattr_t` and `posix_spawn_file_actions_t` are pointers on macOS.
    fn pipe(fds: i32[2]&) -> i32;
    fn read_buf(fd: i32, buf: u8&, n: u64) -> i64 = "read";
    fn write_buf(fd: i32, buf: const u8&, n: u64) -> i64 = "write";
    fn posix_spawnattr_init(attr: u64&) -> i32;
    fn posix_spawnattr_destroy(attr: u64&) -> i32;
    fn posix_spawnattr_setflags(attr: u64&, flags: i16) -> i32;
    fn posix_spawnattr_setsigmask(attr: u64&, mask: u8[128]&) -> i32;
    fn posix_spawnattr_setsigdefault(attr: u64&, mask: u8[128]&) -> i32;
    fn posix_spawn_file_actions_init(actions: u64&) -> i32;
    fn posix_spawn_file_actions_destroy(actions: u64&) -> i32;
    fn posix_spawn_file_actions_adddup2(actions: u64&, fd: i32, to: i32) -> i32;
    fn posix_spawn_file_actions_addclose(actions: u64&, fd: i32) -> i32;
    fn posix_spawn_file_actions_addinherit_np(actions: u64&, fd: i32) -> i32;
    fn posix_spawn_file_actions_addopen(actions: u64&, fd: i32, path: u64, flags: i32, mode: i32) -> i32;
    fn posix_spawn_file_actions_addchdir_np(actions: u64&, path: u64) -> i32;
    fn posix_spawn(pid: i32&, path: u64, actions: u64&, attr: u64&, argv: u64, envp: u64) -> i32;
    fn _NSGetEnviron() -> u64;
    fn malloc(n: u64) -> u64;
    fn free(p: u64);
    fn strlen(p: u64) -> u64;
    fn poke(dst: u64, src: const u8&, n: u64) -> u64 = "memcpy";
    fn poke_u64(dst: u64, src: u64&, n: u64) -> u64 = "memcpy";
    fn peek_u64(dst: u64&, src: u64, n: u64) -> u64 = "memcpy";
    fn peek_bytes(dst: u8&, src: u64, n: u64) -> u64 = "memcpy";
    fn waitid(idtype: i32, id: i32, info: u8[128]&, options: i32) -> i32;
    fn waitpid(pid: i32, status: i32&, options: i32) -> i32;
    fn kill(pid: i32, sig: i32) -> i32;
    fn access(path: const u8&, mode: i32) -> i32;
    fn getcwd(buf: u8[4096]&, n: u64) -> u64;
    // `struct sigaction` on macOS: the handler, a 32-bit mask and the flags, 16 bytes.
    fn sigaction(sig: i32, act: u8[16]&, old: u64) -> i32;
    fn sigaction_get(sig: i32, act: u64, old: u8[16]&) -> i32 = "sigaction";
    // The file-system primitives (3.18). `open` takes its mode as a variadic argument, bound like `fcntl_both`;
    // `openat` is only called without O_CREAT, so it needs no mode.
    fn open_both(path: const u8&, flags: i32, p2: i64, p3: i64, p4: i64, p5: i64, p6: i64, p7: i64, mode: i64) -> i32 = "open";
    fn openat3(dirfd: i32, name: const u8&, flags: i32) -> i32 = "openat";
    fn unlinkat(dirfd: i32, name: const u8&, flags: i32) -> i32;
    fn mkdir(path: const u8&, mode: u16) -> i32;
    fn readlink(path: const u8&, buf: u8[4097]&, size: u64) -> i64;
    fn fchmod(fd: i32, mode: u16) -> i32;
    fn fchmodat(dirfd: i32, path: const u8&, mode: u16, flags: i32) -> i32;
    fn flock(fd: i32, op: i32) -> i32;
    fn geteuid() -> u32;
    fn lseek(fd: i32, off: i64, whence: i32) -> i64;
    fn getattrlistat(dirfd: i32, name: const u8&, attrs: u8[24]&, buf: u8[64]&, size: u64, options: u64) -> i32;
    fn fgetattrlist(fd: i32, attrs: u8[24]&, buf: u8[64]&, size: u64, options: u32) -> i32;
    fn getattrlistbulk(dirfd: i32, attrs: u8[24]&, buf: u64, size: u64, options: u64) -> i32;
    // Extended access lists, read in their text form (`aukio::path_owner`).
    fn acl_get_link_np(path: const u8&, ty: i32) -> u64;
    fn acl_to_text(acl: u64, len: u64) -> u64;
    fn acl_free(p: u64) -> i32;
    // `statfs` with the 64-bit inode layout on both machines (plain `statfs` has the old one on x86-64).
    fn statfs64(path: const u8&, buf: u8[2176]&) -> i32;
}

// kqueue filters and flags.
let EVFILT_READ:   i64 = -1;
let EVFILT_WRITE:  i64 = -2;
let EVFILT_SIGNAL: i64 = -6;
let EVFILT_PROC:   i64 = -5;
let EV_ONESHOT:    i64 = 16;
let NOTE_EXIT:     u64 = 2147483648;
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
fn put_change(slot: i64, ident: u64, filter: i64, flags: i64, udata: u64) { put_change_note(slot, ident, filter, flags, 0, udata); }

// The same with filter flags (`fflags`), as `EVFILT_PROC` takes.
fn put_change_note(slot: i64, ident: u64, filter: i64, flags: i64, fflags: u64, udata: u64) {
    let at = slot * 32;
    put_le(change_buf, at, ident, 8);
    put_le(change_buf, at + 8, (65536 + filter) as u64, 2);
    put_le(change_buf, at + 10, flags as u64, 2);
    put_le(change_buf, at + 12, fflags, 4);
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
    // SIGPIPE as the program started with it is what children get back.
    original_sigpipe = signal(13, 1);
    // A child's exit status needs SIGCHLD at its default: an inherited "ignore" (or SA_NOCLDWAIT) lets the kernel reap
    // children at once and lose their status.
    var act: u8[16] = [0; 16];
    sigaction_get(20, 0, act);
    var handler: u64 = 0;
    for k in 8 { handler = handler | ((act[k] as u64) << (8 * k)); }
    let flags: i64 = act[12];
    if handler == 1 || flags & 32 != 0 {
        for k in 16 { act[k] = 0; }
        sigaction(20, act, 0);
    }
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
    if orphans > 0 { reap_orphans(); }
    if orphans == 0 {
        wait_os(until);
        return;
    }
    // Released children that have not ended yet are reaped as soon as they have: every 10 milliseconds for the first
    // second after the last release or reap, then once a second, so one that never dies does not keep the loop busy.
    let cap = clock_ns() + orphan_interval();
    wait_os(if until > cap { cap } else { until });
    reap_orphans();
}

fn wait_os(until: i64) {
    settle_signals();
    var n: i32 = 0;
    if late_children > 0 {
        // A child that had ended before its wait was armed: report it, and do not sleep.
        report_late_children();
        var zero = Timespec { 0, 0 };
        n = kevent_wait(kq, 0, 0, events_buf, 256, zero);
    } else if late & wanted != 0 {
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
        if filter == 65531 {
            aukio::detail_os_event(udata, aukio::detail_READABLE);
        } else if filter == 65530 {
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
    if e == 2 { return aukio::Err.NotFound; }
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

// ---- child processes ----
//
// A child is started with `posix_spawn`: in a new session (`POSIX_SPAWN_SETSID`, macOS 10.15), so it has no
// controlling terminal and leads its own process group; with every descriptor closed except those set up for it
// (`POSIX_SPAWN_CLOEXEC_DEFAULT`); with the signal mask the program started with and SIGPIPE at its default. Strings
// and pointer arrays for the child are built in C memory (`malloc`). The exit is watched with kqueue's `EVFILT_PROC`
// and `NOTE_EXIT`. macOS has no parent-death signal: a child of a program that is killed outright keeps running and
// sees its pipes end.

// Pathnames the runtime gives programs use `/` only.
let WINDOWS_PATHS: bool = false;

// `reaped`: its status was collected; `lost`: someone else reaped it (SIGCHLD ignored after the runtime started), so
// its process id may belong to another process now and is never signalled again.
struct ChildRec {
    pid:    i32  = 0,
    used:   bool = false,
    orphan: bool = false,
    late:   bool = false,
    armed:  bool = false,
    reaped: bool = false,
    lost:   bool = false,
    handle: u64  = 0,
}
// Released children that have not been reaped yet.
var orphans: i64 = 0;
// When an orphan was last added or reaped.
var orphan_change: i64 = 0;
// The SIGPIPE disposition the program started with.
var original_sigpipe: u64           = 0;
var children:         ChildRec[>..] = [];
var late_children:    i64           = 0;
var info128:          u8[128]       = [0; 128];

// Opens a pipe for a child: the parent's end nonblocking, both ends close-on-exec. Zero, or the failure.
fn pipe_open(parent_reads: bool, parent_end: i64&, child_end: i64&) -> i64 {
    var fds: i32[2] = [-1, -1];
    if pipe(fds) < 0 { return failure(errno()); }
    fcntl_both(fds[0], 2, 1, 0, 0, 0, 0, 0, 1);
    fcntl_both(fds[1], 2, 1, 0, 0, 0, 0, 0, 1);
    let p = if parent_reads { fds[0] } else { fds[1] };
    let c = if parent_reads { fds[1] } else { fds[0] };
    let flags = fcntl_both(p, 3, 0, 0, 0, 0, 0, 0, 0);
    let want = (flags | 4) as i64;
    fcntl_both(p, 4, want, 0, 0, 0, 0, 0, want);
    parent_end = p;
    child_end = c;
    return 0;
}

// The number the child knows an extra pipe by: the descriptor it is put on.
fn child_number(child_end: i64, child_fd: i32) -> i64 { return child_fd; }

// Registers the parent's end of a pipe with kqueue, edge triggered (`EV_CLEAR`), for the one direction it is used in.
fn pipe_register(fd: i64, handle: u64, reading: bool) -> i64 {
    put_change(0, fd as u64, if reading { EVFILT_READ } else { EVFILT_WRITE }, EV_ADD | EV_CLEAR, handle);
    if apply(1) == 0 { return 0; }
    return failure(errno());
}

// Closing the descriptor removes its events from the kqueue, so there is nothing to undo.
fn pipe_unregister(fd: i64) {}

// Reads up to `n` bytes: the count (0 at the end), -1 when nothing is there yet, or the failure.
fn pipe_read(fd: i64, buf: u8&, n: i64) -> i64 {
    loop {
        let r = read_buf(fd as i32, buf, n as u64);
        if r >= 0 { return r; }
        let e = errno();
        if e == 4 { continue; }
        if pending(e) { return AGAIN; }
        return failure(e);
    }
}

// Writes up to `n` bytes: the count, -1 when the pipe is full, or the failure (EPIPE once the child closed its end;
// SIGPIPE is ignored).
fn pipe_write(fd: i64, buf: const u8&, n: i64) -> i64 {
    loop {
        let r = write_buf(fd as i32, buf, n as u64);
        if r >= 0 { return r; }
        let e = errno();
        if e == 4 { continue; }
        if pending(e) { return AGAIN; }
        return failure(e);
    }
}

// Closes the parent's end of a pipe. `close` is never retried on `EINTR`.
fn pipe_close(fd: i64) { close(fd as i32); }

// Closes the parent's copy of a child's end.
fn child_end_close(fd: i64) { if fd >= 0 { close(fd as i32); } }

// Writes the absolute form of `path` into `out`: `path` itself when it starts with `/`, else it after the current
// directory. False when the current directory cannot be read.
fn absolute(path: const u8[:], out: u8[>..]&) -> bool {
    if path.len > 0 && path[0] == '/' {
        out.append(path);
        return true;
    }
    var buf: u8[4096] = [0; 4096];
    if getcwd(buf, 4096) == 0 { return false; }
    var n = 0;
    while n < 4096 && buf[n] != 0 { n += 1; }
    out.append(buf[..n]);
    if n == 0 || buf[n - 1] != '/' { out.push('/'); }
    out.append(path);
    return true;
}

// Whether `path` (NUL-free) names a regular file this process may execute.
fn is_program(path: const u8[:]) -> bool {
    if !file_exists(path) { return false; }
    var z: u8[>..] = [];
    z.append(path);
    z.push(0);
    return access(z[0], 1) == 0;
}

// Copies `text` into C memory with a NUL after it.
fn c_string(text: const u8[:]) -> u64 {
    let p = malloc((text.len + 1) as u64);
    aukio::detail_require(p != 0, "aukio: out of memory starting a child");
    if text.len > 0 { poke(p, text[0], text.len as u64); }
    var zero: u8 = 0;
    poke(p + (text.len as u64), zero, 1);
    return p;
}

fn put_ptr(array: u64, index: i64, value: u64) {
    var v = value;
    poke_u64(array + ((index * 8) as u64), v, 8);
}

fn get_ptr(array: u64, index: i64) -> u64 {
    var v: u64 = 0;
    peek_u64(v, array + ((index * 8) as u64), 8);
    return v;
}

// Whether the C string `entry` ("NAME=value") is for `name`.
fn entry_is(entry: u64, name: const u8[:]) -> bool {
    let n = strlen(entry) as i64;
    if n <= name.len { return false; }
    var head: u8[>..] = [];
    for k in name.len + 1 { head.push(0); }
    peek_bytes(head[0], entry, (name.len + 1) as u64);
    if head[name.len] != '=' { return false; }
    for k in name.len { if head[k] != name[k] { return false; } }
    return true;
}

// Starts a child running the program at `path` (NUL-terminated) with the command's arguments, environment changes and
// directory, its descriptors set up from `maps`. Fills in the backend's child index and the process id. Zero, or the
// failure.
fn spawn(bytes: const u8[:], path: const u8[:], maps: const aukio::detail_Map[:], sys: i64&, pid: i64&) -> i64 {
    var owned: u64[>..] = [];
    var argc = 0;
    var at = 0;
    var tag: u8 = 0;
    var from = 0;
    var to = 0;
    var envs = false;
    loop {
        at = aukio::detail_cmd_next(bytes, at, tag, from, to);
        if at < 0 { break; }
        if tag == aukio::detail_TAG_PROGRAM || tag == aukio::detail_TAG_ARG { argc += 1; }
        if tag == aukio::detail_TAG_SET || tag == aukio::detail_TAG_REMOVE || tag == aukio::detail_TAG_CLEAR { envs = true; }
    }
    let argv = malloc(((argc + 1) * 8) as u64);
    aukio::detail_require(argv != 0, "aukio: out of memory starting a child");
    owned.push(argv);
    // The environment: the parent's own, or a new list when the command changes it. Entries kept from the parent are
    // its own strings; new ones are made here.
    let environ = get_ptr(_NSGetEnviron(), 0);
    var env_list: u64[>..] = [];
    var k = 0;
    loop {
        let e = get_ptr(environ, k);
        if e == 0 { break; }
        env_list.push(e);
        k += 1;
    }
    var dir: u64 = 0;
    var n = 0;
    var name_from = 0;
    var name_to = 0;
    at = 0;
    loop {
        at = aukio::detail_cmd_next(bytes, at, tag, from, to);
        if at < 0 { break; }
        if tag == aukio::detail_TAG_PROGRAM || tag == aukio::detail_TAG_ARG {
            let s = c_string(bytes[from..to]);
            owned.push(s);
            put_ptr(argv, n, s);
            n += 1;
        } else if tag == aukio::detail_TAG_CLEAR {
            // Entries dropped from the list become 0 and are skipped below.
            for j in env_list.len { env_list[j] = 0; }
        } else if tag == aukio::detail_TAG_SET || tag == aukio::detail_TAG_REMOVE {
            for j in env_list.len { if env_list[j] != 0 && entry_is(env_list[j], bytes[from..to]) { env_list[j] = 0; } }
            name_from = from;
            name_to = to;
        } else if tag == aukio::detail_TAG_VALUE {
            var entry: u8[>..] = [];
            entry.append(bytes[name_from..name_to]);
            entry.push('=');
            entry.append(bytes[from..to]);
            let s = c_string(entry);
            owned.push(s);
            env_list.push(s);
        } else if tag == aukio::detail_TAG_DIR {
            dir = c_string(bytes[from..to]);
            owned.push(dir);
        }
    }
    put_ptr(argv, n, 0);
    var envp = environ;
    if envs {
        envp = malloc(((env_list.len + 1) * 8) as u64);
        aukio::detail_require(envp != 0, "aukio: out of memory starting a child");
        owned.push(envp);
        var m = 0;
        for e in env_list {
            if e != 0 {
                put_ptr(envp, m, e);
                m += 1;
            }
        }
        put_ptr(envp, m, 0);
    }
    let cpath = c_string(path[..path.len - 1]);
    owned.push(cpath);
    let null_path = c_string("/dev/null");
    owned.push(null_path);

    var attr:    u64 = 0;
    var actions: u64 = 0;
    posix_spawnattr_init(attr);
    posix_spawn_file_actions_init(actions);
    // POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF.
    posix_spawnattr_setflags(attr, 17420);
    put64mask(mask_buf, original);
    posix_spawnattr_setsigmask(attr, mask_buf);
    // SIGPIPE back to its default, unless the program started with it ignored: then the child keeps it ignored.
    put64mask(old_buf, if original_sigpipe == 1 { 0 } else { signal_bit(13) });
    posix_spawnattr_setsigdefault(attr, old_buf);
    // Every source goes above all targets and sources first, so placing one cannot overwrite another's source.
    var top: i64 = 2;
    for m in maps {
        if m.child_fd > top { top = m.child_fd; }
        if m.end > top { top = m.end; }
    }
    for j in maps.len {
        let m = maps[j];
        if m.mode == 1 { posix_spawn_file_actions_adddup2(actions, m.end as i32, (top + 1 + j) as i32); }
        if m.mode == 0 { posix_spawn_file_actions_addopen(actions, (top + 1 + j) as i32, null_path, 2, 0); }
    }
    for j in maps.len {
        let m = maps[j];
        if m.mode == 2 {
            posix_spawn_file_actions_addinherit_np(actions, m.child_fd);
        } else {
            posix_spawn_file_actions_adddup2(actions, (top + 1 + j) as i32, m.child_fd);
            posix_spawn_file_actions_addclose(actions, (top + 1 + j) as i32);
        }
    }
    if dir != 0 { posix_spawn_file_actions_addchdir_np(actions, dir); }
    var child: i32 = 0;
    let r = posix_spawn(child, cpath, actions, attr, argv, envp);
    posix_spawn_file_actions_destroy(actions);
    posix_spawnattr_destroy(attr);
    for q in owned { free(q); }
    if r != 0 { return failure(r); }
    var i: i64 = -1;
    for j in children.len { if !children[j].used { i = j; break; } }
    if i < 0 {
        children.push(ChildRec {});
        i = children.len - 1;
    }
    children[i] = ChildRec { child, true, false, false, false, false, false, 0 };
    sys = i;
    pid = child;
    return 0;
}

// A task waits for child `i` to end: watch it with `EVFILT_PROC`, one-shot. A child that has already ended (kqueue
// refuses a process that is gone, and one that ended just before may never report) is reported by the next wait.
fn proc_arm(i: i64, handle: u64) {
    let c .= children[i];
    c.handle = handle;
    c.armed = true;
    put_change_note(0, c.pid as u64, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, handle);
    if apply(1) != 0 || exited(c.pid) {
        if !c.late {
            c.late = true;
            late_children += 1;
        }
    }
}

// The wait for child `i` ended.
fn proc_disarm(i: i64) {
    let c .= children[i];
    c.armed = false;
    put_change_note(0, c.pid as u64, EVFILT_PROC, EV_DELETE, NOTE_EXIT, 0);
    apply(1);
    if c.late {
        c.late = false;
        late_children -= 1;
    }
}

fn report_late_children() {
    for k in children.len {
        if children[k].late {
            children[k].late = false;
            late_children -= 1;
            if children[k].armed { aukio::detail_os_event(children[k].handle, aukio::detail_READABLE); }
        }
    }
}

// Whether child `pid` has ended, without reaping it: 1 when it has, 0 while it runs, -1 when it is not this process's
// child any more (reaped elsewhere).
fn state(pid: i32) -> i64 {
    for k in 128 { info128[k] = 0; }
    // waitid(P_PID, pid, WEXITED | WNOHANG | WNOWAIT); si_pid at offset 12 is set once it has.
    if waitid(1, pid, info128, 4 | 1 | 32) < 0 { return if errno() == 10 { -1 } else { 0 }; }
    var v: i64 = 0;
    for k in 4 { v = v | ((info128[12 + k] as i64) << (8 * k)); }
    return if v != 0 { 1 } else { 0 };
}

fn exited(pid: i32) -> bool { return state(pid) != 0; }

// Whether child `i` has ended. When it has, whatever it left in its process group is killed while it is still a
// zombie (so its process and group ids cannot have been reused), it is reaped, and its exit code or signal is filled
// in: 1. 0 while it runs. `ECHILD` when its status was taken by someone else: it is never signalled again.
fn proc_poll(i: i64, asked: i32, code: i32&, signal: i32&) -> i64 {
    let c .= children[i];
    if c.lost { return failure(10); }
    let s = state(c.pid);
    if s == 0 { return 0; }
    if s < 0 {
        c.lost = true;
        return failure(10);
    }
    kill(0 - c.pid, 9);
    var status: i32 = 0;
    var r:      i32 = -1;
    loop {
        r = waitpid(c.pid, status, 0);
        if r < 0 && errno() == 4 { continue; }
        break;
    }
    if r < 0 {
        c.lost = true;
        return failure(10);
    }
    c.reaped = true;
    if status & 127 == 0 {
        code = (status >> 8) & 255;
        signal = 0;
    } else {
        code = -1;
        signal = status & 127;
    }
    return 1;
}

// Sends `sig` to child `i`'s whole process group (it leads one). Zero, or the failure; a group that is already gone
// is not a failure. A reaped or lost child is never signalled: its ids may belong to someone else.
fn proc_signal(i: i64, sig: i32) -> i64 {
    let c = children[i];
    if c.reaped || c.lost { return 0; }
    if kill(0 - c.pid, sig) < 0 {
        let e = errno();
        if e != 3 { return failure(e); }
    }
    return 0;
}

// Forgets child `i`. One that was not reaped yet stays as an orphan that the runtime reaps from its loop once it has
// ended (it was killed with its group before), so it never stays a zombie and the release never waits.
fn proc_release(i: i64, reaped: bool) {
    proc_disarm(i);
    let c .= children[i];
    if c.reaped || c.lost || reaped {
        c.used = false;
    } else {
        c.orphan = true;
        orphans += 1;
        orphan_change = clock_ns();
    }
}

// How long the loop may sleep while orphans remain: 10 ms for a second after the last change, then 1 s.
fn orphan_interval() -> i64 { return if clock_ns() - orphan_change < 1000000000 { 10000000 } else { 1000000000 }; }

// Reaps the orphans that have ended.
fn reap_orphans() {
    for k in children.len {
        if children[k].used && children[k].orphan {
            var status: i32 = 0;
            let r = waitpid(children[k].pid, status, 1);
            if r == children[k].pid || (r < 0 && errno() == 10) {
                children[k].used = false;
                children[k].orphan = false;
                orphans -= 1;
                orphan_change = clock_ns();
            }
        }
    }
}

// ---- file system (3.18) ----
//
// The primitives under `aukio::path_kind`, `aukio::create_private_dir`, `aukio::remove_tree`, `aukio::try_lock_file`
// and `aukio::remove_locked_file`. Every entry below a removal's root is reached relative to an open folder
// descriptor: `openat` with O_NOFOLLOW and O_DIRECTORY, so a link is never followed and only a folder is entered;
// `unlinkat` removes an entry by name, which for a link removes the link. A folder that is a mount point, or on another
// device than the removal's parent, is never entered. Kinds, owners, devices, file ids and mount status come from
// `getattrlistat` and `fgetattrlist` and listings from `getattrlistbulk` (macOS 10.10): one layout on every
// architecture, where `stat` and `readdir` have two on x86-64.

// `struct attrlist`: a count, then five bitmaps (common at 4, volume at 8, directory at 12, file at 16, fork at 20).
// The entry attributes asked for: ATTR_CMN_DEVID (2), ATTR_CMN_OBJTYPE (8), ATTR_CMN_OWNERID (0x8000) and
// ATTR_CMN_FILEID (0x2000000), returned in that order after a 32-bit length: device at 4, type at 8, owner at 12, file
// id (64 bits) at 16. The mount attributes: ATTR_CMN_DEVID and ATTR_DIR_MOUNTSTATUS (4): device at 4, status at 8.
var attr_info:  u8[24] = [0; 24];
var attr_mount: u8[24] = [0; 24];
var attr_mode:  u8[24] = [0; 24];
var attr_names: u8[24] = [0; 24];
// For `fs_owner`: ATTR_CMN_DEVID, ATTR_CMN_FSID, ATTR_CMN_OBJTYPE, ATTR_CMN_OWNERID, ATTR_CMN_ACCESSMASK (0x20000)
// and ATTR_CMN_FILEID: device at 4, file-system id (64 bits) at 8, type at 16, owner at 20, mode at 24, file id (64
// bits) at 28.
var attr_owner: u8[24]   = [0; 24];
var attr_buf:   u8[64]   = [0; 64];
var name_buf:   u8[1025] = [0; 1025];
// The getattrlistbulk buffer, made once: one read returns at most this many bytes of records.
var bulk: u64 = 0;
let BULK:     i64 = 4096;
let AT_FDCWD: i32 = -2;
// O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK.
let O_DIR_NOFOLLOW: i32 = 1048576 | 256 | 16777216 | 4;
let UNKNOWN:        u64 = 18446744073709551615;

// Whether the file-system calls can run here: always on macOS.
fn fs_ready() -> bool { return true; }

// Whether `c` separates path components: `/` only.
fn fs_sep(c: u8) -> bool { return c == '/'; }

fn attr_list(a: u8[24]&, common: u32, dir: u32) {
    for k in 24 { a[k] = 0; }
    // ATTR_BIT_MAP_COUNT.
    a[0] = 5;
    for i in 4 { a[4 + i] = ((common >> (8 * i)) & 255) as! u8; }
    for i in 4 { a[12 + i] = ((dir >> (8 * i)) & 255) as! u8; }
}

fn attr_u32(off: i64) -> u32 { var v: u32 = 0; for i in 4 { v = v | ((attr_buf[off + i] as u32) << (8 * i)); } return v; }
fn attr_u64(off: i64) -> u64 { var v: u64 = 0; for i in 8 { v = v | ((attr_buf[off + i] as u64) << (8 * i)); } return v; }
// The device, the object type, the owner and the file id of what `attr_buf` holds after `info_at` or `info_fd`.
fn attr_dev() -> u64 { return attr_u32(4); }
fn attr_type() -> u32 { return attr_u32(8); }
fn attr_uid() -> u32 { return attr_u32(12); }
fn attr_file() -> u64 { return attr_u64(16); }

// The kind code of a `fsobj_type_t`: 1 file (VREG), 2 folder (VDIR), 3 link (VLNK), 4 anything else.
fn kind_of(t: u32) -> i64 {
    if t == 1 { return 1; }
    if t == 2 { return 2; }
    if t == 5 { return 3; }
    return 4;
}

// `text` with a NUL after it in `name_buf`; false when it does not fit.
fn cstr(text: const u8[:]) -> bool {
    if text.len >= 1025 { return false; }
    for k in text.len { name_buf[k] = text[k]; }
    name_buf[text.len] = 0;
    return true;
}

// The attributes of entry `name_buf` of folder `dirfd`, not following a final link (FSOPT_NOFOLLOW): 0 or the failure.
fn info_at(dirfd: i32) -> i64 {
    attr_list(attr_info, 2 | 8 | 32768 | 33554432, 0);
    if getattrlistat(dirfd, name_buf[0], attr_info, attr_buf, 64, 1) < 0 { return failure(errno()); }
    return 0;
}

// The attributes of open descriptor `fd`.
fn info_fd(fd: i32) -> i64 {
    attr_list(attr_info, 2 | 8 | 32768 | 33554432, 0);
    if fgetattrlist(fd, attr_info, attr_buf, 64, 0) < 0 { return failure(errno()); }
    return 0;
}

// The device of open folder `fd`, UNKNOWN when it cannot be read or when the folder is a mount point or an automount
// trigger (DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER), so that neither ever matches.
fn mount_of(fd: i32) -> u64 {
    attr_list(attr_mount, 2, 4);
    if fgetattrlist(fd, attr_mount, attr_buf, 64, 0) < 0 { return UNKNOWN; }
    if attr_u32(8) & 3 != 0 { return UNKNOWN; }
    return attr_u32(4);
}

// The kind of what is at `path`, not following a final link: 0 nothing (ENOENT, ENOTDIR), 1 to 4 as `kind_of`, or
// the failure.
fn fs_kind(path: const u8[:]) -> i64 {
    if !cstr(path) { return failure(63); }
    let r = info_at(AT_FDCWD);
    if r < 0 {
        let e = (-1000 - r) as i32;
        if e == 2 || e == 20 { return 0; }
        return r;
    }
    return kind_of(attr_type());
}

// Who may change what is at `path` (`aukio::path_owner`): the kind code times 16 plus the ownership code (0 private, 1
// shared, 2 another owner, 3 unknown, 4 root's, 5 root's and shared), plus 8 for a folder with S_ISVTX, 0 when nothing
// is there (ENOENT, ENOTDIR), or the failure. The owner and mode come from one `getattrlistat` that does not follow a
// link (macOS has no O_PATH, and opening the entry would need permission on it); for an entry of the user's or root's
// with no group or other write bit the extended access list is read too (`acl_get_link_np`, not following a link) and
// judged by `aukio::detail_acl_text`. The device and file id are read again afterwards: a path that names something
// else by then is unknown.
fn fs_owner(path: const u8[:]) -> i64 {
    if !cstr(path) { return failure(63); }
    // ATTR_CMN_DEVID, ATTR_CMN_FSID, ATTR_CMN_OBJTYPE, ATTR_CMN_OWNERID, ATTR_CMN_ACCESSMASK, ATTR_CMN_FILEID: device
    // at 4, file-system id at 8, type at 16, owner at 20, mode at 24, file id at 28.
    attr_list(attr_owner, 2 | 4 | 8 | 32768 | 131072 | 33554432, 0);
    if getattrlistat(AT_FDCWD, name_buf[0], attr_owner, attr_buf, 64, 1) < 0 {
        let e = errno();
        if e == 2 || e == 20 { return 0; }
        return failure(e);
    }
    let kind = kind_of(attr_u32(16));
    let uid = attr_u32(20);
    let mode = attr_u32(24) & 4095;
    let dev = attr_u32(4);
    let fsid = attr_u64(8);
    let file = attr_u64(28);
    if kind == 3 || !local_fs(fsid) { return kind * 16 + aukio::detail_OWN_UNKNOWN; }
    let me = uid == geteuid();
    if !me && uid != 0 { return kind * 16 + aukio::detail_OWN_OTHER; }
    // S_ISVTX on a folder: only an entry's owner, the folder's owner and root may remove or rename it.
    let sticky = if kind == 2 && mode & 512 != 0 { aukio::detail_OWN_STICKY } else { 0 };
    // The same test for the caller's own and for root's. S_IWGRP | S_IWOTH.
    if mode & 18 != 0 { return kind * 16 + sticky + (if me { aukio::detail_OWN_SHARED } else { aukio::detail_OWN_SYSTEM_SHARED }); }
    var own = aukio::detail_OWN_PRIVATE;
    // ACL_TYPE_EXTENDED.
    let acl = acl_get_link_np(name_buf[0], 256);
    if acl == 0 {
        // ENOENT: no extended list; ENOTSUP and EOPNOTSUPP: a file system without them.
        let e = errno();
        if e != 2 && e != 45 && e != 102 { own = aukio::detail_OWN_UNKNOWN; }
    } else {
        let t = acl_to_text(acl, 0);
        if t == 0 {
            own = aukio::detail_OWN_UNKNOWN;
        } else {
            let n = strlen(t);
            var text: u8[>..] = [];
            for k in n as i64 { text.push(0); }
            if n > 0 { peek_bytes(text[0], t, n); }
            own = aukio::detail_acl_text(text[..], geteuid());
            acl_free(t);
        }
        acl_free(acl);
    }
    if getattrlistat(AT_FDCWD, name_buf[0], attr_owner, attr_buf, 64, 1) < 0 || attr_u32(4) != dev || attr_u64(28) != file {
        own = aukio::detail_OWN_UNKNOWN;
    }
    if !me { own = aukio::detail_system(own); }
    return kind * 16 + own + (if own == aukio::detail_OWN_UNKNOWN { 0 } else { sticky });
}

var statfs_buf: u8[2176] = [0; 2176];

// Whether the volume of the path in `name_buf`, whose file-system id `getattrlistat` gave as `fsid`, keeps owners of
// its own. `statfs` follows a link at the path, so it must be about the same volume: the same file-system id, or else
// a volume mounted at exactly that path (the root of the sealed system volume, a snapshot, has another id in
// `getattrlistat` than in `statfs`; a link put at the path cannot be the mount point of what it points to).
fn local_fs(fsid: u64) -> bool {
    if statfs64(name_buf[0], statfs_buf) != 0 { return false; }
    // struct statfs: f_fsid (8 bytes) at 48, f_flags at 64, f_fstypename (16 bytes) at 72, f_mntonname (1024) at 88.
    var v: u64 = 0;
    for i in 8 { v = v | ((statfs_buf[48 + i] as u64) << (8 * i)); }
    if v != fsid {
        var k = 0;
        while k < 1024 && statfs_buf[88 + k] == name_buf[k] && name_buf[k] != 0 { k += 1; }
        if k >= 1024 || statfs_buf[88 + k] != 0 || name_buf[k] != 0 { return false; }
    }
    var flags: u32 = 0;
    for i in 4 { flags = flags | ((statfs_buf[64 + i] as u32) << (8 * i)); }
    var e = 72;
    while e < 88 && statfs_buf[e] != 0 { e += 1; }
    return aukio::detail_mac_fs_local(statfs_buf[72..e], flags);
}

var link_buf: u8[4097] = [0; 4097];

// The target of the link at `path` (`aukio::read_link`), appended to `out`: 0, NOT_LINK (EINVAL: not a link), GONE
// (ENOENT, ENOTDIR), LINK_UNSUP when it fills the whole buffer (`readlink` cuts a longer target short without saying
// so, and a target of LINK_MAX + 1 bytes or more is not reported), or the failure.
fn fs_read_link(path: const u8[:], out: u8[>..]&) -> i64 {
    if !cstr(path) { return failure(63); }
    let n = readlink(name_buf[0], link_buf, 4097);
    if n < 0 {
        let e = errno();
        if e == 22 { return aukio::detail_FS_NOT_LINK; }
        if e == 2 || e == 20 { return aukio::detail_FS_GONE; }
        return failure(e);
    }
    if n >= 4097 { return aukio::detail_FS_LINK_UNSUP; }
    out.append(link_buf[..n]);
    return 0;
}

// Opens the folder at `path` for listing (O_DIRECTORY | O_NOFOLLOW, so a link is refused): the descriptor, NOT_FOLDER
// (a link, a file or anything else), GONE (nothing there), or the failure.
fn fs_open_folder(path: const u8[:]) -> i64 {
    if !cstr(path) { return failure(63); }
    let fd = open_dir(AT_FDCWD);
    if fd < 0 {
        let e = errno();
        if e == 62 || e == 20 { return aukio::detail_FS_NOT_FOLDER; }
        if e == 2 { return aukio::detail_FS_GONE; }
        return failure(e);
    }
    return fd;
}

// Creates one folder at `path` and checks it (`fs_private_check`): 0, the system's code (positive) when something was
// already there, or the failure. `mkdir(path, 0700)` can only be narrowed by the umask, never widened, and the umask
// is never changed.
fn fs_private_dir(path: const u8[:]) -> i64 {
    if !cstr(path) { return failure(63); }
    if mkdir(name_buf[0], 448) < 0 {
        let e = errno();
        if e == 17 { return 17; }
        return failure(e);
    }
    return fs_private_check(path);
}

// The permission bits of entry `name_buf` of `AT_FDCWD`, not following a link (ATTR_CMN_ACCESSMASK), or -1.
fn mode_at() -> i64 {
    attr_list(attr_mode, 131072, 0);
    if getattrlistat(AT_FDCWD, name_buf[0], attr_mode, attr_buf, 64, 1) < 0 { return -1; }
    return attr_u32(4) & 4095;
}

// Whether open folder `fd` lists nothing (getattrlistbulk never lists `.` and `..`), reading no further than its
// first name.
fn listed_empty(fd: i32) -> bool {
    var names:  u8[>..]  = [];
    var bounds: i64[>..] = [];
    loop {
        let l = fs_list(fd, false, names, bounds);
        if l < 0 || bounds.len > 0 { return false; }
        if l == 0 { return true; }
    }
}

// Checks that what is at `path` now is the folder `fs_private_dir` just made, and gives it mode 0700: opened without
// following a link, a folder owned by the effective user, with an empty listing, so a folder of the user's that someone
// swapped in after the `mkdir`, with content, is refused (EPERM for another owner or kind, ENOTEMPTY for content). When
// the umask took the owner's own read or search bit, the folder cannot be opened yet: it is then checked by path, not
// following a link, given 0700 with `fchmodat(AT_SYMLINK_NOFOLLOW)` (which changes a link itself, never its target),
// and opened and checked again; if it then turns out not to be empty, its old mode is put back. 0 or the failure.
fn fs_private_check(path: const u8[:]) -> i64 {
    if !cstr(path) { return failure(63); }
    var fd = open_dir(AT_FDCWD);
    var old: i64 = -1;
    if fd < 0 && errno() == 13 {
        if info_at(AT_FDCWD) != 0 || kind_of(attr_type()) != 2 || attr_uid() != geteuid() { return failure(1); }
        old = mode_at();
        if old < 0 { return failure(errno()); }
        // AT_SYMLINK_NOFOLLOW.
        if fchmodat(AT_FDCWD, name_buf[0], 448, 32) < 0 { return failure(errno()); }
        fd = open_dir(AT_FDCWD);
    }
    if fd < 0 { return failure(errno()); }
    var r = info_fd(fd);
    if r == 0 && (kind_of(attr_type()) != 2 || attr_uid() != geteuid()) { r = failure(1); }
    if r == 0 && !listed_empty(fd) { r = failure(66); }
    if r == 0 {
        if fchmod(fd, 448) < 0 { r = failure(errno()); }
    } else if old >= 0 {
        fchmod(fd, old as! u16);
    }
    close(fd);
    return r;
}

// `openat(dirfd, name_buf, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)`.
fn open_dir(dirfd: i32) -> i32 { return openat3(dirfd, name_buf[0], O_DIR_NOFOLLOW); }

// Opens or creates the lock file at `path` (O_NOFOLLOW, O_NOCTTY, mode 0600 when new), checks that it is a regular
// file of the effective user's, takes `flock(LOCK_EX | LOCK_NB)`, and checks that the path, not following a link,
// still names that file (device and file id); if not, it closes it and tries again, eight times at most. The
// descriptor, -1 when another open file holds the lock, NOT_SAME when the path kept changing, or the failure: EINVAL
// for something that is not a regular file, EACCES for another user's file.
fn fs_lock(path: const u8[:]) -> i64 {
    for tries in 8 {
        if !cstr(path) { return failure(63); }
        // O_RDWR | O_CREAT | O_NOFOLLOW | O_NOCTTY | O_CLOEXEC | O_NONBLOCK; the mode is variadic (see `fcntl_both`).
        let flags: i64 = 2 | 512 | 256 | 131072 | 16777216 | 4;
        let fd = open_both(name_buf[0], flags as i32, 384, 0, 0, 0, 0, 0, 384);
        if fd < 0 { return failure(errno()); }
        var r = info_fd(fd);
        if r == 0 && kind_of(attr_type()) != 1 { r = failure(22); }
        if r == 0 && attr_uid() != geteuid() { r = failure(13); }
        if r == 0 && flock(fd, 6) < 0 {
            let e = errno();
            r = if e == 35 { -1 } else { failure(e) };
        }
        if r < 0 {
            close(fd);
            return r;
        }
        let dev = attr_dev();
        let file = attr_file();
        cstr(path);
        if info_at(AT_FDCWD) == 0 && attr_dev() == dev && attr_file() == file { return fd; }
        close(fd);
    }
    return aukio::detail_FS_NOT_SAME;
}

// Removes `path` if, not following a link, it names the file locked as `h` (device and file id): 0, GONE when it names
// nothing or something else (left in place), or the failure. `h` stays open: the caller releases it after.
fn fs_lock_remove(h: i64, path: const u8[:]) -> i64 {
    var r = info_fd(h as i32);
    if r != 0 { return r; }
    let dev = attr_dev();
    let file = attr_file();
    if !cstr(path) { return failure(63); }
    r = info_at(AT_FDCWD);
    if r != 0 {
        let e = -1000 - r;
        if e == 2 || e == 20 { return aukio::detail_FS_GONE; }
        return r;
    }
    if attr_dev() != dev || attr_file() != file { return aukio::detail_FS_GONE; }
    if unlinkat(AT_FDCWD, name_buf[0], 0) == 0 { return 0; }
    let e = errno();
    if e == 2 { return aukio::detail_FS_GONE; }
    return failure(e);
}

// Closes a descriptor of the file-system calls.
fn fs_close(h: i64) { if h >= 0 { close(h as i32); } }

// Opens the folder that holds the last component of `path` into `parent` and puts that component into `name`: 0 or
// the failure (see the Linux backend).
fn fs_root(path: const u8[:], parent: i64&, name: u8[>..]&) -> i64 {
    var end = path.len;
    while end > 0 && path[end - 1] == '/' { end -= 1; }
    if end == 0 { return failure(22); }
    var cut = end;
    while cut > 0 && path[cut - 1] != '/' { cut -= 1; }
    let base = path[cut..end];
    if (base.len == 1 && base[0] == '.') || (base.len == 2 && base[0] == '.' && base[1] == '.') { return failure(22); }
    var ok = false;
    if cut == 0 { ok = cstr("."); } else if cut == 1 { ok = cstr("/"); } else { ok = cstr(path[..cut - 1]); }
    if !ok { return failure(63); }
    // O_DIRECTORY | O_CLOEXEC: the parent components are followed.
    let fd = openat3(AT_FDCWD, name_buf[0], 1048576 | 16777216);
    if fd < 0 { return failure(errno()); }
    parent = fd;
    name.clear();
    name.append(base);
    return 0;
}

// Opens entry `name` of folder `dir` as a folder, never following a link: the descriptor, NOT_FOLDER, GONE,
// OTHER_DEVICE (a mount point, or a folder on another device than `device`), or the failure.
fn fs_enter(dir: i64, name: const u8[:], device: u64) -> i64 {
    if !cstr(name) { return failure(63); }
    let fd = open_dir(dir as i32);
    if fd < 0 {
        let e = errno();
        if e == 62 || e == 20 { return aukio::detail_FS_NOT_FOLDER; }
        if e == 2 { return aukio::detail_FS_GONE; }
        return failure(e);
    }
    let m = mount_of(fd);
    if m == UNKNOWN || m != device {
        close(fd);
        return aukio::detail_FS_OTHER_DEVICE;
    }
    return fd;
}

// The device of an open folder. The removal's parent may itself be a mount point; only its device matters.
fn fs_device(h: i64) -> u64 {
    if info_fd(h as i32) != 0 { return UNKNOWN; }
    return attr_dev();
}

// Removes entry `name` of folder `dir`, which is not a folder: 0, GONE, IS_FOLDER, or the failure. macOS answers EPERM
// for a folder, so that is checked.
fn fs_unlink(dir: i64, name: const u8[:]) -> i64 {
    if !cstr(name) { return failure(63); }
    if unlinkat(dir as i32, name_buf[0], 0) == 0 { return 0; }
    let e = errno();
    if e == 2 { return aukio::detail_FS_GONE; }
    if e == 21 || e == 1 {
        if info_at(dir as i32) == 0 && kind_of(attr_type()) == 2 { return aukio::detail_FS_IS_FOLDER; }
    }
    return failure(e);
}

// Closes folder `h` and removes the empty folder `name` of `parent`: 0, GONE, NOT_FOLDER (the folder is gone and an
// entry that is not a folder has its name now), NOT_SAME (it is not empty: entries were added after it was listed, or
// another folder has its name now), or the failure. Nothing is removed in the last three cases.
fn fs_rmdir(parent: i64, name: const u8[:], h: i64) -> i64 {
    fs_close(h);
    if !cstr(name) { return failure(63); }
    // AT_REMOVEDIR.
    if unlinkat(parent as i32, name_buf[0], 128) == 0 { return 0; }
    let e = errno();
    if e == 2 { return aukio::detail_FS_GONE; }
    if e == 20 { return aukio::detail_FS_NOT_FOLDER; }
    if e == 66 || e == 17 { return aukio::detail_FS_NOT_SAME; }
    return failure(e);
}

// Appends the names of one bounded read of folder `dir`'s listing to `names` with their bounds: 1 when it read
// something, 0 at the end, GONE when the folder was removed after it was opened (ENOENT), or the failure. One
// `getattrlistbulk` of at most BULK bytes, continuing where the
// descriptor's last read stopped, or from the start when `restart`; it never lists `.` and `..`. Each record is its
// length, the returned-attributes set (20 bytes), then the name's `attrreference_t` (an offset from itself and a length
// with the NUL).
fn fs_list(dir: i64, restart: bool, names: u8[>..]&, bounds: i64[>..]&) -> i64 {
    if bulk == 0 {
        bulk = malloc(BULK as u64);
        aukio::detail_require(bulk != 0, "aukio: out of memory listing a folder");
    }
    if restart && lseek(dir as i32, 0, 0) < 0 { return failure(errno()); }
    // ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME.
    attr_list(attr_names, 2147483648 | 1, 0);
    var rec: u8[1100] = [0; 1100];
    let n = getattrlistbulk(dir as i32, attr_names, bulk, BULK as u64, 0);
    if n < 0 {
        let e = errno();
        if e == 2 { return aukio::detail_FS_GONE; }
        return failure(e);
    }
    if n == 0 { return 0; }
    var off: u64 = 0;
    for k in n {
        peek_bytes(rec[0], bulk + off, 32);
        var len: i64 = 0;
        for i in 4 { len = len | ((rec[i] as i64) << (8 * i)); }
        if len < 32 || len > 1100 || (off as i64) + len > BULK { return failure(5); }
        peek_bytes(rec[0], bulk + off, len as u64);
        var at: i64 = 0;
        for i in 4 { at = at | ((rec[24 + i] as i64) << (8 * i)); }
        var nl: i64 = 0;
        for i in 4 { nl = nl | ((rec[28 + i] as i64) << (8 * i)); }
        let s = 24 + at;
        var e = s;
        while e < len && e < s + nl && rec[e] != 0 { e += 1; }
        if e > s {
            bounds.push(names.len);
            names.append(rec[s..e]);
            bounds.push(names.len);
        }
        off += len as u64;
    }
    return 1;
}

// A name as UTF-8 text, appended to `out`: names are bytes here already.
fn fs_name_text(name: const u8[:], out: u8[>..]&) { out.append(name); }
