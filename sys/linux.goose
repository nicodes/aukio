namespace aukio_sys;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.os;

// The Linux backend: epoll for descriptors, one timerfd re-armed to the exact earliest deadline for timers, one
// signalfd for the signals a task waits on, and child processes started with fork and exec and watched through
// pidfds. Everything is a plain call into the C library, bound by name; no C source exists. The portable half is src/io/os.goose, which the backend reports to.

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
    // Child processes.
    fn pipe2(fds: i32[2]&, flags: i32) -> i32;
    // `fcntl` is variadic; a fixed third argument works on both Linux ABIs (draft 11).
    fn fcntl3(fd: i32, cmd: i32, arg: i64) -> i32 = "fcntl";
    fn read_buf(fd: i32, buf: u8&, n: u64) -> i64 = "read";
    fn write_buf(fd: i32, buf: const u8&, n: u64) -> i64 = "write";
    fn read_i32(fd: i32, v: i32&, n: u64) -> i64 = "read";
    fn write_i32(fd: i32, v: i32&, n: u64) -> i64 = "write";
    fn fork() -> i32;
    fn setsid() -> i32;
    fn getppid() -> i32;
    // `prctl` is variadic too; fixed arguments, as for `fcntl`.
    fn prctl(op: i32, a2: u64, a3: u64, a4: u64, a5: u64) -> i32;
    fn dup2(from: i32, to: i32) -> i32;
    fn open_at(path: u64, flags: i32) -> i32 = "open";
    fn chdir_at(path: u64) -> i32 = "chdir";
    fn execv_at(path: u64, argv: u64) -> i32 = "execv";
    fn setenv_at(name: u64, value: u64, overwrite: i32) -> i32 = "setenv";
    fn unsetenv_at(name: u64) -> i32 = "unsetenv";
    fn clearenv() -> i32;
    fn _exit(code: i32);
    fn malloc(n: u64) -> u64;
    fn free(p: u64);
    fn poke(dst: u64, src: const u8&, n: u64) -> u64 = "memcpy";
    fn poke_u64(dst: u64, src: u64&, n: u64) -> u64 = "memcpy";
    fn syscall3(nr: i64, a: i64, b: i64, c: i64) -> i64 = "syscall";
    fn waitid(idtype: i32, id: i32, info: u8[128]&, options: i32) -> i32;
    fn waitpid(pid: i32, status: i32&, options: i32) -> i32;
    fn kill(pid: i32, sig: i32) -> i32;
    fn access(path: const u8&, mode: i32) -> i32;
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
    if polled == 0 {
        wait_os(until);
        return;
    }
    // Children without a pidfd are checked every 10 milliseconds while a task waits for one.
    let cap = clock_ns() + 10000000;
    wait_os(if until > cap { cap } else { until });
    poll_children();
}

fn wait_os(until: i64) {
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
    if e == 2 { return aukio::Err.NotFound; }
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

// ---- child processes ----
//
// A child is started with fork and execv. Between the two, the child (a copy of this single-threaded program) starts a
// new session, so it has no controlling terminal and leads its own process group; asks to be killed when the parent
// dies (`PR_SET_PDEATHSIG`); puts its pipes and the null device on the descriptors asked for; marks every other
// descriptor close-on-exec (`close_range`, Linux 5.11, where it exists); restores the signal mask and SIGPIPE the
// program started with; changes directory and environment; and execs. A close-on-exec pipe carries an exec failure's
// errno back. Strings and pointer arrays for the child are built in C memory (`malloc`), never in Goose memory,
// which has no address to put in an array (draft 86).
// The exit is watched through a pidfd (`pidfd_open`, Linux 5.3) in epoll; without one, a waiting task's child is
// checked every 10 milliseconds.

// Pathnames the runtime gives programs use `/` only.
let WINDOWS_PATHS: bool = false;

struct ChildRec { pid: i32 = 0, pidfd: i32 = -1, used: bool = false, orphan: bool = false, polled: bool = false, handle: u64 = 0 }
var children: ChildRec[>..] = [];
// Children whose exit is checked by polling, because there is no pidfd.
var polled:  i64     = 0;
var info128: u8[128] = [0; 128];

// Opens a pipe for a child: the parent's end nonblocking, both ends close-on-exec. Zero, or the failure.
fn pipe_open(parent_reads: bool, parent_end: i64&, child_end: i64&) -> i64 {
    var fds: i32[2] = [-1, -1];
    if pipe2(fds, 524288) < 0 { return failure(errno()); }
    let p = if parent_reads { fds[0] } else { fds[1] };
    let c = if parent_reads { fds[1] } else { fds[0] };
    let flags = fcntl3(p, 3, 0);
    fcntl3(p, 4, flags | 2048);
    parent_end = p;
    child_end = c;
    return 0;
}

// The number the child knows an extra pipe by: the descriptor it is put on.
fn child_number(child_end: i64, child_fd: i32) -> i64 { return child_fd; }

// Registers the parent's end of a pipe with epoll, edge triggered, for the one direction it is used in.
fn pipe_register(fd: i64, handle: u64, reading: bool) -> i64 {
    var events = EPOLLET;
    if reading { events = events | EPOLLIN | EPOLLRDHUP; } else { events = events | EPOLLOUT; }
    if ctl(1, fd as i32, events, handle) == 0 { return 0; }
    return failure(errno());
}

// Removes the parent's end of a pipe from epoll. The descriptor stays open.
fn pipe_unregister(fd: i64) { epoll_ctl_null(ep, 2, fd as i32, 0); }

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

// What the child does between fork and exec; it never returns. `maps` are the descriptors to set up and `max_fd` the
// highest descriptor any of them names.
fn child_side(maps: const aukio::detail_Map[:], err_fd: i32, parent: i32, path: u64, argv: u64, env_names: const u64[:],
              env_values: const u64[:], env_tags: const u8[:], dir: u64, null_path: u64) {
    setsid();
    // Linux sends SIGKILL to the child when the parent dies; if it died before this, stop now.
    prctl(1, 9, 0, 0, 0);
    if getppid() != parent { _exit(127); }
    // Every source is moved above all target descriptors first, so placing one cannot overwrite another's source.
    var top: i32 = err_fd;
    for m in maps {
        if m.child_fd > top { top = m.child_fd; }
        if m.end > top { top = m.end as i32; }
    }
    // The exec-failure pipe moves above them too (close-on-exec still), or placing a target could overwrite it.
    var report_fd = fcntl3(err_fd, 1030, top + 1);
    if report_fd < 0 { report_fd = err_fd; }
    if report_fd > top { top = report_fd; }
    var moved: i32[11] = [-1; 11];
    for k in maps.len {
        let m = maps[k];
        var src: i32 = -1;
        if m.mode == 1 { src = m.end as i32; }
        if m.mode == 0 { src = open_at(null_path, 2); }
        if src >= 0 { moved[k] = fcntl3(src, 0, top + 1); }
        if src >= 0 && moved[k] < 0 { report(report_fd); }
    }
    for k in maps.len {
        if moved[k] >= 0 {
            if dup2(moved[k], maps[k].child_fd) < 0 { report(report_fd); }
        }
    }
    for k in maps.len { if moved[k] >= 0 { close(moved[k]); } }
    // Every other descriptor is closed at exec: mark the gaps between the targets, and everything above them.
    var from:    i64     = 3;
    var targets: u8[256] = [0; 256];
    for m in maps { if m.child_fd >= 0 && m.child_fd < 256 { targets[m.child_fd as i64] = 1; } }
    var fd: i64 = 3;
    while fd < 256 {
        if targets[fd] == 1 {
            if fd > from { syscall3(436, from, fd - 1, 4); }
            from = fd + 1;
        }
        fd += 1;
    }
    syscall3(436, from, 4294967295, 4);
    // The signal mask and SIGPIPE as the program started with them.
    put64mask(mask_buf, original);
    sigprocmask(2, mask_buf, info_buf);
    signal(13, 0);
    if dir != 0 && chdir_at(dir) < 0 { report(report_fd); }
    for k in env_tags.len {
        let tag = env_tags[k];
        if tag == aukio::detail_TAG_CLEAR { clearenv(); }
        if tag == aukio::detail_TAG_REMOVE { unsetenv_at(env_names[k]); }
        if tag == aukio::detail_TAG_SET { setenv_at(env_names[k], env_values[k], 1); }
    }
    execv_at(path, argv);
    report(report_fd);
}

// Sends errno to the parent through the exec-failure pipe and ends the child.
fn report(err_fd: i32) {
    var e = errno();
    write_i32(err_fd, e, 4);
    _exit(127);
}

// Starts a child running the program at `path` (NUL-terminated) with the command's arguments, environment changes and
// directory, its descriptors set up from `maps`. Fills in the backend's child index and the process id. Zero, or the
// failure (an exec failure's errno included).
fn spawn(bytes: const u8[:], path: const u8[:], maps: const aukio::detail_Map[:], sys: i64&, pid: i64&) -> i64 {
    // Everything the child needs is made before the fork: argv, the environment changes and the directory in C memory.
    var argc = 1;
    var envc = 0;
    var at = 0;
    var tag: u8 = 0;
    var from = 0;
    var to = 0;
    loop {
        at = aukio::detail_cmd_next(bytes, at, tag, from, to);
        if at < 0 { break; }
        if tag == aukio::detail_TAG_ARG { argc += 1; }
        if tag == aukio::detail_TAG_SET || tag == aukio::detail_TAG_REMOVE || tag == aukio::detail_TAG_CLEAR { envc += 1; }
    }
    var owned: u64[>..] = [];
    let argv = malloc(((argc + 1) * 8) as u64);
    aukio::detail_require(argv != 0, "aukio: out of memory starting a child");
    owned.push(argv);
    var names:  u64[>..] = [];
    var values: u64[>..] = [];
    var tags:   u8[>..]  = [];
    var dir:    u64      = 0;
    var n = 0;
    at = 0;
    loop {
        at = aukio::detail_cmd_next(bytes, at, tag, from, to);
        if at < 0 { break; }
        if tag == aukio::detail_TAG_PROGRAM || tag == aukio::detail_TAG_ARG {
            let s = c_string(bytes[from..to]);
            owned.push(s);
            put_ptr(argv, n, s);
            n += 1;
        } else if tag == aukio::detail_TAG_SET || tag == aukio::detail_TAG_REMOVE || tag == aukio::detail_TAG_CLEAR {
            let s = c_string(bytes[from..to]);
            owned.push(s);
            names.push(s);
            values.push(0);
            tags.push(tag);
        } else if tag == aukio::detail_TAG_VALUE {
            let s = c_string(bytes[from..to]);
            owned.push(s);
            if values.len > 0 { values[values.len - 1] = s; }
        } else if tag == aukio::detail_TAG_DIR {
            dir = c_string(bytes[from..to]);
            owned.push(dir);
        }
    }
    put_ptr(argv, n, 0);
    let cpath = c_string(path[..path.len - 1]);
    owned.push(cpath);
    let null_path = c_string("/dev/null");
    owned.push(null_path);
    var fds:    i32[2] = [-1, -1];
    var result: i64    = 0;
    if pipe2(fds, 524288) < 0 {
        result = failure(errno());
    } else {
        let parent = getpid();
        let child = fork();
        if child == 0 {
            close(fds[0]);
            child_side(maps, fds[1], parent, cpath, argv, names, values, tags, dir, null_path);
            _exit(127);
        }
        close(fds[1]);
        if child < 0 {
            result = failure(errno());
        } else {
            // The pipe closes at a successful exec; an errno arrives when the child failed before or at it.
            var code: i32 = 0;
            var got:  i64 = 0;
            loop {
                got = read_i32(fds[0], code, 4);
                if got < 0 && errno() == 4 { continue; }
                break;
            }
            if got == 4 {
                var status: i32 = 0;
                while waitpid(child, status, 0) < 0 && errno() == 4 {}
                result = failure(code);
            } else {
                sys = child_add(child);
                pid = child;
            }
        }
        close(fds[0]);
    }
    for q in owned { free(q); }
    return result;
}

// Records a started child: its pidfd, registered with epoll and disarmed, when the kernel has pidfds.
fn child_add(pid: i32) -> i64 {
    var i: i64 = -1;
    for k in children.len { if !children[k].used { i = k; break; } }
    if i < 0 {
        children.push(ChildRec {});
        i = children.len - 1;
    }
    let pidfd = syscall3(434, pid, 0, 0) as i32;
    children[i] = ChildRec { pid, pidfd, true, false, false, 0 };
    if pidfd >= 0 { ctl(1, pidfd, EPOLLONESHOT, 0); }
    return i;
}

// A task waits for child `i` to end: arm its pidfd, one-shot and level triggered (it is readable once the child has
// ended), or poll for it.
fn proc_arm(i: i64, handle: u64) {
    let c .= children[i];
    c.handle = handle;
    if c.pidfd >= 0 {
        ctl(3, c.pidfd, EPOLLIN | EPOLLONESHOT, handle);
    } else if !c.polled {
        c.polled = true;
        polled += 1;
    }
}

// The wait for child `i` ended.
fn proc_disarm(i: i64) {
    let c .= children[i];
    if c.polled {
        c.polled = false;
        polled -= 1;
    }
}

// Reports every polled child that has ended (no pidfd).
fn poll_children() {
    for k in children.len {
        let c = children[k];
        if c.used && c.polled && exited(c.pid) { aukio::detail_os_event(c.handle, aukio::detail_READABLE); }
    }
}

// Whether child `pid` has ended, without reaping it.
fn exited(pid: i32) -> bool {
    for k in 128 { info128[k] = 0; }
    // waitid(P_PID, pid, WEXITED | WNOHANG | WNOWAIT); si_pid at offset 16 is set once it has.
    if waitid(1, pid, info128, 4 | 1 | 16777216) < 0 { return errno() == 10; }
    var v: i64 = 0;
    for k in 4 { v = v | ((info128[16 + k] as i64) << (8 * k)); }
    return v != 0;
}

// Whether child `i` has ended. When it has, whatever it left in its process group is killed, it is reaped, and its
// exit code or signal is filled in: 1. 0 while it runs, or the failure.
fn proc_poll(i: i64, asked: i32, code: i32&, signal: i32&) -> i64 {
    let c .= children[i];
    if !exited(c.pid) { return 0; }
    kill(0 - c.pid, 9);
    var status: i32 = 0;
    var r:      i32 = -1;
    loop {
        r = waitpid(c.pid, status, 0);
        if r < 0 && errno() == 4 { continue; }
        break;
    }
    if r < 0 {
        // Reaped elsewhere (SIGCHLD ignored, or another waitpid): the status is lost.
        code = -1;
        signal = 0;
        return 1;
    }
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
// is not a failure.
fn proc_signal(i: i64, sig: i32) -> i64 {
    let c .= children[i];
    if kill(0 - c.pid, sig) < 0 {
        let e = errno();
        if e != 3 { return failure(e); }
    }
    return 0;
}

// Forgets child `i`. One that was not reaped yet (`reaped` false) stays as an orphan until `reap_orphans` reaps it.
fn proc_release(i: i64, reaped: bool) {
    let c .= children[i];
    if c.polled {
        c.polled = false;
        polled -= 1;
    }
    if c.pidfd >= 0 {
        epoll_ctl_null(ep, 2, c.pidfd, 0);
        close(c.pidfd);
        c.pidfd = -1;
    }
    if reaped { c.used = false; } else { c.orphan = true; }
}

// Reaps the orphans that have ended.
fn reap_orphans() {
    for k in children.len {
        if children[k].used && children[k].orphan {
            var status: i32 = 0;
            let r = waitpid(children[k].pid, status, 1);
            if r == children[k].pid || (r < 0 && errno() == 10) {
                children[k].used = false;
                children[k].orphan = false;
            }
        }
    }
}
