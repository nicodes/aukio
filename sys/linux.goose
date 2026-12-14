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
    fn execve_at(path: u64, argv: u64, envp: u64) -> i32 = "execve";
    fn _exit(code: i32);
    fn malloc(n: u64) -> u64;
    fn free(p: u64);
    fn poke(dst: u64, src: const u8&, n: u64) -> u64 = "memcpy";
    fn poke_u64(dst: u64, src: u64&, n: u64) -> u64 = "memcpy";
    fn peek_u64(dst: u64&, src: u64, n: u64) -> u64 = "memcpy";
    fn peek_bytes(dst: u8&, src: u64, n: u64) -> u64 = "memcpy";
    fn strlen(p: u64) -> u64;
    fn syscall3(nr: i64, a: i64, b: i64, c: i64) -> i64 = "syscall";
    fn waitid(idtype: i32, id: i32, info: u8[128]&, options: i32) -> i32;
    fn waitpid(pid: i32, status: i32&, options: i32) -> i32;
    fn kill(pid: i32, sig: i32) -> i32;
    fn getcwd(buf: u8[4096]&, n: u64) -> u64;
    fn sigaction(sig: i32, act: u8[152]&, old: u64) -> i32;
    fn sigaction_get(sig: i32, act: u64, old: u8[152]&) -> i32 = "sigaction";
    fn getrlimit(resource: i32, limit: u64[2]&) -> i32;
    fn access(path: const u8&, mode: i32) -> i32;
    // The file-system primitives (3.18). `openat` and `open` take a mode only with O_CREAT; a fixed last argument
    // works on both Linux ABIs (draft 11). `fstatat` is the raw system call, since a C library before glibc 2.33 has no
    // `fstatat` symbol; `statx` is the raw system call too (Linux 4.11).
    fn fs_openat(dirfd: i32, name: const u8&, flags: i32, mode: u32) -> i32 = "openat";
    fn fs_open(path: const u8&, flags: i32, mode: u32) -> i32 = "open";
    fn fs_stat(nr: i64, dirfd: i64, name: const u8&, buf: u8[144]&, flags: i64) -> i64 = "syscall";
    fn unlinkat(dirfd: i32, name: const u8&, flags: i32) -> i32;
    fn mkdir(path: const u8&, mode: u32) -> i32;
    fn fs_statx(nr: i64, dirfd: i64, name: const u8&, flags: i64, mask: i64, buf: u8[256]&) -> i64 = "syscall";
    fn chmod(path: const u8&, mode: u32) -> i32;
    fn flock(fd: i32, op: i32) -> i32;
    fn geteuid() -> u32;
    fn fstatfs(fd: i32, buf: u8[128]&) -> i32;
    fn getxattr(path: const u8&, name: const u8&, value: u8[1028]&, size: u64) -> i64;
    fn fgetxattr(fd: i32, name: const u8&, value: u8[1028]&, size: u64) -> i64;
    fn lseek(fd: i32, off: i64, whence: i32) -> i64;
    fn readlink(path: const u8&, buf: u8[4097]&, size: u64) -> i64;
}
// `dlsym` finds the address of the C library's `environ`, which a child's environment starts from. It is in libc from
// glibc 2.34 and in libdl before; libdl.so.2 exists in both and resolves it either way.
extern "aukio_dl" {
    fn dlsym(handle: u64, name: const u8&) -> u64;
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
    // epoll_event is packed only on x86-64. Other machines get the natural layout; the backend is built and tested for
    // x86_64 and aarch64 only (see `linux_arch`).
    if linux_arch() == 1 { record = 12; data_off = 4; } else { record = 16; data_off = 8; }
    ep = epoll_create1(524288);
    aukio::detail_require(ep >= 0, "aukio: epoll_create1 failed");
    timer_fd = timerfd_create(1, 526336);
    aukio::detail_require(timer_fd >= 0, "aukio: timerfd_create failed");
    ctl(1, timer_fd, EPOLLIN, 0);
    // SIGPIPE as the program started with it is what children get back.
    original_sigpipe = signal(13, 1);
    // A child's exit status needs SIGCHLD at its default: an inherited "ignore" (or SA_NOCLDWAIT) makes the kernel reap
    // children at once and lose their status.
    sigaction_get(17, 0, act_buf);
    var handler: u64 = 0;
    for k in 8 { handler = handler | ((act_buf[k] as u64) << (8 * k)); }
    let flags_lo: i64 = act_buf[136];
    let flags_hi: i64 = act_buf[137];
    let flags = flags_lo | (flags_hi << 8);
    if handler == 1 || flags & 2 != 0 {
        for k in 152 { act_buf[k] = 0; }
        sigaction(17, act_buf, 0);
    }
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
    if orphans > 0 { reap_orphans(); }
    if polled == 0 && orphans == 0 {
        wait_os(until);
        return;
    }
    // Children without a pidfd are checked every 10 milliseconds while a task waits for one, and released children
    // that have not ended yet are reaped as soon as they have: every 10 milliseconds for the first second after the
    // last release or reap, then once a second, so one that never dies does not keep the loop busy.
    let step = if polled > 0 { 10000000 } else { orphan_interval() };
    let cap = clock_ns() + step;
    wait_os(if until > cap { cap } else { until });
    if polled > 0 { poll_children(); }
    if orphans > 0 { reap_orphans(); }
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
// A child is started with fork and execve. Everything it needs is made before the fork: the absolute path, argv, the
// complete environment, the directory, the signal disposition and the scratch memory, all in C memory (`malloc`),
// never in Goose memory, which has no address to put in an array (draft 86). Between fork and exec the child (a
// copy of this single-threaded program) makes only async-signal-safe calls and allocates nothing: it starts a new
// session, so it has no controlling terminal and leads its own process group; asks to be killed when the parent dies
// (`PR_SET_PDEATHSIG`); puts its pipes and the null device on the descriptors asked for; marks every other descriptor
// close-on-exec (`close_range`, Linux 5.11, or else by listing /proc/self/fd with the raw getdents64 system call, or
// else descriptor by descriptor up to the descriptor limit); restores the signal mask and the SIGPIPE disposition the
// program started with; changes directory; and execs. A close-on-exec pipe carries an exec failure's errno back.
// The exit is watched through a pidfd (`pidfd_open`, Linux 5.3) in epoll while a task waits for it; without pidfds
// a waiting task's child is checked every 10 milliseconds.

// Pathnames the runtime gives programs use `/` only.
let WINDOWS_PATHS: bool = false;

// `reaped`: its status was collected; `lost`: someone else reaped it (SIGCHLD ignored after the runtime started), so
// its process id may belong to another process now and is never signalled again.
struct ChildRec {
    pid:    i32  = 0,
    pidfd:  i32  = -1,
    used:   bool = false,
    orphan: bool = false,
    polled: bool = false,
    reaped: bool = false,
    lost:   bool = false,
    armed:  bool = false,
    handle: u64  = 0,
}
var children: ChildRec[>..] = [];
// Children whose exit is checked by polling, because there is no pidfd.
var polled: i64 = 0;
// Released children that have not been reaped yet.
var orphans: i64 = 0;
// When an orphan was last added or reaped.
var orphan_change: i64     = 0;
var info128:       u8[128] = [0; 128];
// The SIGPIPE disposition the program started with, and a `struct sigaction` (glibc layout, 152 bytes).
var original_sigpipe: u64     = 0;
var act_buf:          u8[152] = [0; 152];
// A descriptor-listing buffer in C memory, made before a fork for the child's use.
let DIRENT_BUF: i64 = 4096;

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

// The C library's `environ`: the address of the current environment's pointer array.
fn current_environ() -> u64 {
    let slot = dlsym(0, "environ\0"[0]);
    aukio::detail_require(slot != 0, "aukio: the C library's environ was not found");
    var v: u64 = 0;
    peek_u64(v, slot, 8);
    return v;
}

// Starts a child running the program at `path` (an absolute path, NUL-terminated) with the command's arguments,
// environment changes and directory, its descriptors set up from `maps`. Fills in the backend's child index and the
// process id. Zero, or the failure: `EINVAL` when the directory could not be entered, else the exec failure's errno.
fn spawn(bytes: const u8[:], path: const u8[:], maps: const aukio::detail_Map[:], sys: i64&, pid: i64&) -> i64 {
    var owned: u64[>..] = [];
    var argc = 0;
    var envs = false;
    var at = 0;
    var tag: u8 = 0;
    var from = 0;
    var to = 0;
    loop {
        at = aukio::detail_cmd_next(bytes, at, tag, from, to);
        if at < 0 { break; }
        if tag == aukio::detail_TAG_PROGRAM || tag == aukio::detail_TAG_ARG { argc += 1; }
        if tag == aukio::detail_TAG_SET || tag == aukio::detail_TAG_REMOVE || tag == aukio::detail_TAG_CLEAR { envs = true; }
    }
    let argv = malloc(((argc + 1) * 8) as u64);
    aukio::detail_require(argv != 0, "aukio: out of memory starting a child");
    owned.push(argv);
    // The complete environment is built here, never by setenv in the child: those calls allocate and take a lock.
    let environ = current_environ();
    var env_list: u64[>..] = [];
    if envs {
        var k = 0;
        loop {
            let e = get_ptr(environ, k);
            if e == 0 { break; }
            env_list.push(e);
            k += 1;
        }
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
    let proc_path = c_string("/proc/self/fd");
    owned.push(proc_path);
    let dirents = malloc((DIRENT_BUF + 64) as u64);
    aukio::detail_require(dirents != 0, "aukio: out of memory starting a child");
    owned.push(dirents);
    // The bound of the last-resort descriptor loop, read now: getrlimit is not async-signal-safe.
    var lim:   u64[2] = [0, 0];
    var limit: i64    = 1024;
    if getrlimit(7, lim) == 0 { limit = if lim[0] > 65536 { 65536 } else { lim[0] as i64 }; }
    // SIGPIPE for the child: ignored if the program started with it ignored, else the default.
    for k in 152 { act_buf[k] = 0; }
    if original_sigpipe == 1 { act_buf[0] = 1; }
    var fds:    i32[2] = [-1, -1];
    var result: i64    = 0;
    if pipe2(fds, 524288) < 0 {
        result = failure(errno());
    } else {
        let parent = getpid();
        let child = fork();
        if child == 0 {
            close(fds[0]);
            child_side(maps, fds[1], parent, cpath, argv, envp, dir, null_path, proc_path, dirents, limit);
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
                result = if code & 1048576 != 0 { failure(22) } else { failure(code) };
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

// What the child does between fork and exec; it never returns. Only async-signal-safe calls, no allocation: the
// fork copied one thread of a program whose memory and locks are in whatever state they were.
fn child_side(maps: const aukio::detail_Map[:], err_fd: i32, parent: i32, path: u64, argv: u64, envp: u64, dir: u64,
              null_path: u64, proc_path: u64, dirents: u64, limit: i64) {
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
        if m.mode == 0 {
            // Close-on-exec, so this descriptor itself never reaches the program.
            src = open_at(null_path, 2 | 524288);
            if src < 0 { report(report_fd, 0); }
        }
        if src >= 0 {
            moved[k] = fcntl3(src, 0, top + 1);
            if moved[k] < 0 { report(report_fd, 0); }
            if m.mode == 0 { close(src); }
        }
    }
    for k in maps.len {
        if moved[k] >= 0 {
            if dup2(moved[k], maps[k].child_fd) < 0 { report(report_fd, 0); }
        }
    }
    for k in maps.len { if moved[k] >= 0 { close(moved[k]); } }
    // Every other descriptor is closed at exec: mark the gaps between the targets, and everything above them.
    var targets: u8[256] = [0; 256];
    for m in maps { if m.child_fd >= 0 && m.child_fd < 256 { targets[m.child_fd as i64] = 1; } }
    var ok = true;
    var from: i64 = 3;
    var fd:   i64 = 3;
    while fd < 256 {
        if targets[fd] == 1 {
            if fd > from && syscall3(436, from, fd - 1, 4) != 0 { ok = false; }
            from = fd + 1;
        }
        fd += 1;
    }
    if ok && syscall3(436, from, 4294967295, 4) != 0 { ok = false; }
    if !ok { cloexec_rest(targets, proc_path, dirents, limit); }
    // The signal mask and SIGPIPE as the program started with them.
    put64mask(child_mask, original);
    sigprocmask(2, child_mask, child_old);
    sigaction(13, act_buf, 0);
    if dir != 0 && chdir_at(dir) < 0 { report(report_fd, 1); }
    execve_at(path, argv, envp);
    report(report_fd, 0);
}

var child_mask: u8[128] = [0; 128];
var child_old:  u8[128] = [0; 128];

// Without `close_range` (before Linux 5.11): marks every descriptor but the targets close-on-exec, from the list in
// /proc/self/fd read with the raw getdents64 system call into memory made before the fork, or, without /proc or when
// the listing cannot be read to its end, one by one up to the descriptor limit.
fn cloexec_rest(targets: const u8[:], proc_path: u64, dirents: u64, limit: i64) {
    // When the listing cannot be read to its end (getdents64 fails at once or partway), the bounded loop below marks
    // every number instead. O_RDONLY | O_DIRECTORY | O_CLOEXEC, where O_DIRECTORY is 0x10000 on x86-64 and 0x4000 on
    // arm64; on a machine whose values are not known here (`linux_arch` is 0) the listing is skipped and every number
    // is marked. `linux_arch` was found by `init`, before the fork.
    let machine = linux_arch();
    let dfd = if machine == 0 { -1 } else { open_at(proc_path, (if machine == 1 { 65536 } else { 16384 }) | 524288) };
    if dfd >= 0 {
        let nr: i64 = if machine == 1 { 217 } else { 61 };
        var head:     u8[48] = [0; 48];
        var complete: bool   = false;
        loop {
            let n = syscall3(nr, dfd, dirents as i64, DIRENT_BUF);
            if n == 0 { complete = true; }
            if n <= 0 { break; }
            var off: i64 = 0;
            while off < n {
                // struct linux_dirent64: d_ino, d_off, d_reclen (u16 at 16), d_type, d_name (at 19).
                peek_bytes(head[0], dirents + (off as u64), 48);
                let lo: i64 = head[16];
                let hi: i64 = head[17];
                let reclen = lo | (hi << 8);
                if reclen <= 0 { break; }
                var v:      i64  = 0;
                var digits: bool = false;
                var k = 19;
                while k < 48 && head[k] >= '0' && head[k] <= '9' {
                    v = v * 10 + (head[k] - '0');
                    digits = true;
                    k += 1;
                }
                if digits && v >= 3 && v != dfd && !(v < 256 && targets[v] == 1) { fcntl3(v as i32, 2, 1); }
                off += reclen;
            }
        }
        close(dfd);
        if complete { return; }
    }
    var fd: i64 = 3;
    while fd < limit {
        if !(fd < 256 && targets[fd] == 1) { fcntl3(fd as i32, 2, 1); }
        fd += 1;
    }
}

// Sends errno to the parent through the exec-failure pipe and ends the child. `dir` marks a failed chdir.
fn report(fd: i32, dir: i32) {
    var e = errno();
    if dir != 0 { e = e | 1048576; }
    write_i32(fd, e, 4);
    _exit(127);
}

// Records a started child, with its pidfd when the kernel has pidfds. The pidfd joins epoll only while a task waits.
fn child_add(pid: i32) -> i64 {
    var i: i64 = -1;
    for k in children.len { if !children[k].used { i = k; break; } }
    if i < 0 {
        children.push(ChildRec {});
        i = children.len - 1;
    }
    let pidfd = syscall3(434, pid, 0, 0) as i32;
    children[i] = ChildRec { pid, if pidfd >= 0 { pidfd } else { -1 }, true, false, false, false, false, false, 0 };
    return i;
}

// A task waits for child `i` to end: add its pidfd to epoll, one-shot and level triggered (it is readable once the
// child has ended), or poll for it.
fn proc_arm(i: i64, handle: u64) {
    let c .= children[i];
    c.handle = handle;
    if c.pidfd >= 0 {
        if !c.armed {
            if ctl(1, c.pidfd, EPOLLIN | EPOLLONESHOT, handle) != 0 { ctl(3, c.pidfd, EPOLLIN | EPOLLONESHOT, handle); }
            c.armed = true;
        } else {
            ctl(3, c.pidfd, EPOLLIN | EPOLLONESHOT, handle);
        }
    } else if !c.polled {
        c.polled = true;
        polled += 1;
    }
}

// The wait for child `i` ended: its pidfd leaves epoll, so it reports nothing while nobody waits.
fn proc_disarm(i: i64) {
    let c .= children[i];
    if c.armed {
        epoll_ctl_null(ep, 2, c.pidfd, 0);
        c.armed = false;
    }
    if c.polled {
        c.polled = false;
        polled -= 1;
    }
}

// Reports every polled child that has ended (no pidfd).
fn poll_children() {
    for k in children.len {
        let c = children[k];
        if c.used && c.polled && state(c.pid) != 0 { aukio::detail_os_event(c.handle, aukio::detail_READABLE); }
    }
}

// Whether child `pid` has ended, without reaping it: 1 when it has, 0 while it runs, -1 when it is not this process's
// child any more (reaped elsewhere).
fn state(pid: i32) -> i64 {
    for k in 128 { info128[k] = 0; }
    // waitid(P_PID, pid, WEXITED | WNOHANG | WNOWAIT); si_pid at offset 16 is set once it has.
    if waitid(1, pid, info128, 4 | 1 | 16777216) < 0 { return if errno() == 10 { -1 } else { 0 }; }
    var v: i64 = 0;
    for k in 4 { v = v | ((info128[16 + k] as i64) << (8 * k)); }
    return if v != 0 { 1 } else { 0 };
}

// Whether child `i` has ended. When it has, whatever it left in its process group is killed while it is still a
// zombie (so its process and group ids cannot have been reused), it is reaped, and its exit code or signal is filled
// in: 1. 0 while it runs. `ECHILD` when its status was taken by someone else (SIGCHLD ignored after the runtime
// started): it is never signalled again.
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
    let c .= children[i];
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
    if c.pidfd >= 0 {
        close(c.pidfd);
        c.pidfd = -1;
    }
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
// `unlinkat` removes an entry by name, which for a link removes the link. A folder that is the root of a mount, or on
// another mount than the removal's parent, is never entered (`statx`, else /proc/self/fdinfo, else the device). These
// calls work without `init`, so the machine is found here too.

// The machine, as `aukio::detail_linux_arch` classifies uname's machine field: 1 x86_64, 2 aarch64, 0 anything else
// (whose flag values, system-call numbers and `stat` layout are not known here); -1 until found.
var arch: i64 = -1;

fn linux_arch() -> i64 {
    if arch < 0 {
        var u: u8[1600] = [0; 1600];
        uname(u);
        // utsname fields are 65 bytes each; the machine name is the fifth, NUL-terminated.
        var e = 260;
        while e < 324 && u[e] != 0 { e += 1; }
        arch = aukio::detail_linux_arch(u[260..e]);
    }
    return arch;
}

// Whether the file-system calls can run on this machine.
fn fs_ready() -> bool { return linux_arch() > 0; }

// Whether `c` separates path components: `/` only.
fn fs_sep(c: u8) -> bool { return c == '/'; }

fn fs_x86() -> bool { return linux_arch() == 1; }

var stat_buf:   u8[144]  = [0; 144];
var statx_buf:  u8[256]  = [0; 256];
var name_buf:   u8[4097] = [0; 4097];
var fdinfo_buf: u8[1024] = [0; 1024];
// The getdents64 buffer, made once: one read returns at most this many bytes of records.
var dents: u64 = 0;
let DENTS:    i64 = 4096;
let AT_FDCWD: i64 = -100;
// Mount identities are tagged by where they came from, so that two kinds never compare equal; UNKNOWN never matches.
let MOUNT_ID:  u64 = 4611686018427387904;
let MOUNT_DEV: u64 = 2305843009213693952;
let UNKNOWN:   u64 = 18446744073709551615;

fn o_directory() -> i32 { return if fs_x86() { 65536 } else { 16384 }; }
fn o_nofollow() -> i32 { return if fs_x86() { 131072 } else { 32768 }; }
// O_CLOEXEC | O_NONBLOCK (a special file never blocks an open).
fn o_common() -> i32 { return 524288 | 2048; }

// `text` with a NUL after it in `name_buf`; false when it does not fit.
fn cstr(text: const u8[:]) -> bool {
    if text.len >= 4097 { return false; }
    for k in text.len { name_buf[k] = text[k]; }
    name_buf[text.len] = 0;
    return true;
}

// `prefix` and then the decimal digits of `n` with a NUL after them in `name_buf`.
fn cstr_number(prefix: const u8[:], n: i64) {
    for k in prefix.len { name_buf[k] = prefix[k]; }
    var digits: u8[24] = [0; 24];
    var d = 0;
    var v = n;
    loop {
        digits[d] = ('0' + (v % 10)) as! u8;
        d += 1;
        v = v / 10;
        if v == 0 { break; }
    }
    for k in d { name_buf[prefix.len + k] = digits[d - 1 - k]; }
    name_buf[prefix.len + d] = 0;
}

// `fstatat(dirfd, name_buf, flags)` into `stat_buf`: zero or the failure.
fn stat_name(dirfd: i64, flags: i64) -> i64 {
    let nr: i64 = if fs_x86() { 262 } else { 79 };
    if fs_stat(nr, dirfd, name_buf[0], stat_buf, flags) < 0 { return failure(errno()); }
    return 0;
}

// `fstat(fd)` into `stat_buf` (AT_EMPTY_PATH; works on an O_PATH descriptor too).
fn stat_fd(fd: i64) -> i64 {
    name_buf[0] = 0;
    return stat_name(fd, 4096);
}

fn stat_u32(off: i64) -> u32 { var v: u32 = 0; for i in 4 { v = v | ((stat_buf[off + i] as u32) << (8 * i)); } return v; }
fn stat_u64(off: i64) -> u64 { var v: u64 = 0; for i in 8 { v = v | ((stat_buf[off + i] as u64) << (8 * i)); } return v; }
fn stat_mode() -> u32 { return stat_u32(if fs_x86() { 24 } else { 16 }); }
fn stat_uid() -> u32 { return stat_u32(if fs_x86() { 28 } else { 24 }); }
// `st_nlink`: 64 bits at 16 on x86-64, 32 bits at 20 on arm64.
fn stat_nlink() -> u64 { return if fs_x86() { stat_u64(16) } else { stat_u32(20) }; }
// `st_dev` and `st_ino` lead the structure on both machines.
fn stat_dev() -> u64 { return stat_u64(0); }
fn stat_ino() -> u64 { return stat_u64(8); }

fn statx_u32(off: i64) -> u32 { var v: u32 = 0; for i in 4 { v = v | ((statx_buf[off + i] as u32) << (8 * i)); } return v; }
fn statx_u64(off: i64) -> u64 { var v: u64 = 0; for i in 8 { v = v | ((statx_buf[off + i] as u64) << (8 * i)); } return v; }

// The mount open descriptor `fd` is on, and in `root` whether it is the root of a mount. From `statx` (STATX_MNT_ID
// and STATX_ATTR_MOUNT_ROOT, Linux 5.8), else from the `mnt_id` line of /proc/self/fdinfo (Linux 3.15; `root` is then
// unknown, false, but a mount root still has another mount id than its parent), else the device only, which does not
// tell a bind mount of the same file system apart. UNKNOWN when none can be read.
fn mount_of(fd: i64, root: bool&) -> u64 {
    root = false;
    name_buf[0] = 0;
    let nr: i64 = if fs_x86() { 332 } else { 291 };
    // AT_EMPTY_PATH; STATX_TYPE | STATX_MNT_ID. struct statx: stx_mask at 0, stx_attributes at 8,
    // stx_attributes_mask at 56, stx_mnt_id at 144.
    if fs_statx(nr, fd, name_buf[0], 4096, 1 | 4096, statx_buf) == 0 {
        // STATX_ATTR_MOUNT_ROOT.
        root = statx_u64(56) & 8192 != 0 && statx_u64(8) & 8192 != 0;
        if statx_u32(0) & 4096 != 0 { return MOUNT_ID | statx_u64(144); }
    }
    cstr_number("/proc/self/fdinfo/", fd);
    let f = fs_open(name_buf[0], 524288, 0);
    if f >= 0 {
        let n = read_buf(f, fdinfo_buf[0], 1023);
        close(f);
        // A line "mnt_id:\t<digits>".
        var k: i64 = 0;
        while n > 0 && k + 7 < n {
            let line = k == 0 || fdinfo_buf[k - 1] == '\n';
            if line && fdinfo_buf[k] == 'm' && fdinfo_buf[k + 1] == 'n' && fdinfo_buf[k + 2] == 't' && fdinfo_buf[k + 3] == '_'
               && fdinfo_buf[k + 4] == 'i' && fdinfo_buf[k + 5] == 'd' && fdinfo_buf[k + 6] == ':' {
                var j = k + 7;
                while j < n && (fdinfo_buf[j] == '\t' || fdinfo_buf[j] == ' ') { j += 1; }
                var v: u64 = 0;
                var digits = false;
                while j < n && fdinfo_buf[j] >= '0' && fdinfo_buf[j] <= '9' {
                    v = v * 10 + (fdinfo_buf[j] - '0');
                    digits = true;
                    j += 1;
                }
                if digits { return MOUNT_ID | v; }
            }
            k += 1;
        }
    }
    if stat_fd(fd) != 0 { return UNKNOWN; }
    return MOUNT_DEV | stat_dev();
}

// The kind code of a `st_mode`: 1 file, 2 folder, 3 link, 4 anything else.
fn kind_of(mode: u32) -> i64 {
    let t = mode & 61440;
    if t == 32768 { return 1; }
    if t == 16384 { return 2; }
    if t == 40960 { return 3; }
    return 4;
}

// The kind of what is at `path`, not following a final link: 0 nothing (ENOENT, ENOTDIR), 1 to 4 as `kind_of`, or
// the failure.
fn fs_kind(path: const u8[:]) -> i64 {
    if !cstr(path) { return failure(36); }
    let r = stat_name(AT_FDCWD, 256);
    if r < 0 {
        let e = (-1000 - r) as i32;
        if e == 2 || e == 20 { return 0; }
        return r;
    }
    return kind_of(stat_mode());
}

// Who may change what is at `path` (`aukio::path_owner`): the kind code times 16 plus the ownership code (0 private, 1
// shared, 2 another owner, 3 unknown, 4 root's, 5 root's and shared), plus 8 for a folder with S_ISVTX, 0 when nothing
// is there (ENOENT, ENOTDIR), or the failure. From one `fstat` of an O_PATH | O_NOFOLLOW descriptor, which names the
// entry itself (a link too) and needs no permission on it.
fn fs_owner(path: const u8[:]) -> i64 {
    if !cstr(path) { return failure(36); }
    // O_PATH | O_NOFOLLOW | O_CLOEXEC.
    let fd = fs_open(name_buf[0], 2097152 | o_nofollow() | 524288, 0);
    if fd < 0 {
        let e = errno();
        if e == 2 || e == 20 { return 0; }
        return failure(e);
    }
    let r = stat_fd(fd);
    if r != 0 {
        close(fd);
        return r;
    }
    let kind = kind_of(stat_mode());
    let mode = stat_mode();
    let uid = stat_uid();
    var own = aukio::detail_OWN_UNKNOWN;
    var sticky = false;
    if kind != 3 && local_fs(fd) && geteuid() != overflow_uid() {
        let mine = uid == geteuid();
        if !mine && uid != 0 {
            // The overflow uid outside the initial user namespace is what any owner this namespace does not map shows
            // as (in a rootless container, the host's root among them): its real owner is not visible from here. In
            // the initial namespace every uid is mapped, so it is the real overflow user: another owner.
            own = if uid == overflow_uid() && !initial_user_namespace() { aukio::detail_OWN_UNKNOWN } else {
                aukio::detail_OWN_OTHER
            };
        } else if !mine && !initial_user_namespace() {
            // Uid 0 is the system only in the initial user namespace; in any other (a rootless container) it is
            // whoever that namespace maps to 0, an ordinary user of the host.
            own = aukio::detail_OWN_UNKNOWN;
        } else {
            // The same test for the caller's own and for root's: no write bit for group or others (S_IWGRP |
            // S_IWOTH), and for a folder no default access list that lets anyone else write.
            var verdict = aukio::detail_OWN_PRIVATE;
            if mode & 18 != 0 {
                verdict = aukio::detail_OWN_SHARED;
            } else if kind == 2 {
                verdict = default_acl(fd, path);
            }
            own = if mine { verdict } else { aukio::detail_system(verdict) };
        }
        // S_ISVTX on a folder: only an entry's owner, the folder's owner and root may remove or rename it.
        sticky = kind == 2 && mode & 512 != 0;
    }
    close(fd);
    return kind * 16 + own + (if sticky && own != aukio::detail_OWN_UNKNOWN { aukio::detail_OWN_STICKY } else { 0 });
}

// Whether this process runs in the initial user namespace, where uid 0 is the real root: /proc/self/ns/user is the
// initial namespace's file (nsfs, inode PROC_USER_INIT_INO 0xEFFFFFFD), and /proc/self/uid_map, on procfs, maps 0 to
// 0 (`aukio::detail_uid_map_root`). False when either cannot be read or is not on the file system it must be on: a
// /proc that is not the kernel's (a tmpfs or folders mounted over it) cannot pass either check, and only a process
// with mount rights in this process's own namespaces could bind another real nsfs or procfs file there. A namespace
// nested in one whose 0 is the real root (its map reads 0 0 relative to its parent) fails the first check, so it
// counts as not initial: its uid 0 is then `Unknown`, never `System`. Read on every call, not cached: a process may
// move to another user namespace (`unshare`, `setns`), though a namespace's map never changes once written.
fn initial_user_namespace() -> bool {
    var name: u8[>..] = [];
    name.append("/proc/self/ns/user");
    name.push(0);
    // O_PATH | O_CLOEXEC: the namespace file the magic link names.
    let ns = fs_open(name[0], 2097152 | 524288, 0);
    if ns < 0 { return false; }
    var magic: i64 = 0;
    let ok = fstatfs(ns, statfs_buf) == 0 && stat_fd(ns) == 0;
    if ok { for i in 4 { magic = magic | ((statfs_buf[i] as i64) << (8 * i)); } }
    let inode = stat_ino();
    close(ns);
    // NSFS_MAGIC.
    if !ok || magic != 1853056627 || inode != 4026531837 { return false; }
    name.clear();
    name.append("/proc/self/uid_map");
    name.push(0);
    let f = fs_open(name[0], 524288, 0);
    if f < 0 { return false; }
    magic = 0;
    let on_proc = fstatfs(f, statfs_buf) == 0;
    if on_proc { for i in 4 { magic = magic | ((statfs_buf[i] as i64) << (8 * i)); } }
    var buf: u8[256] = [0; 256];
    let n = read_buf(f, buf[0], 256);
    close(f);
    // PROC_SUPER_MAGIC; a map that fills the buffer is not read.
    if !on_proc || magic != 40864 || n <= 0 || n >= 256 { return false; }
    return aukio::detail_uid_map_root(buf[..n]);
}

var statfs_buf: u8[128] = [0; 128];

// Whether descriptor `fd` is on a local file system whose owners and modes are its own (`fstatfs`, which an O_PATH
// descriptor allows; `f_type` leads the structure on both machines).
fn local_fs(fd: i64) -> bool {
    var magic: i64 = 0;
    if aukio::detail_fs_type_test != 0 {
        magic = aukio::detail_fs_type_test;
    } else {
        if fstatfs(fd as i32, statfs_buf) != 0 { return false; }
        for i in 4 { magic = magic | ((statfs_buf[i] as i64) << (8 * i)); }
    }
    return aukio::detail_linux_fs_local(magic);
}

// The overflow user (/proc/sys/kernel/overflowuid): what the system shows for a user it cannot map, and what a
// process of an unmapped user namespace runs as. Read from a file on procfs (PROC_SUPER_MAGIC, as for
// `initial_user_namespace`) and then kept, since only the real root can change it; 65534, the kernel's default, when
// it cannot be read or is not on procfs, and then read again at the next call.
var overflow: i64 = -1;
fn overflow_uid() -> i64 {
    if overflow >= 0 { return overflow; }
    var name: u8[>..] = [];
    name.append("/proc/sys/kernel/overflowuid");
    name.push(0);
    let f = fs_open(name[0], 524288, 0);
    if f < 0 { return 65534; }
    var magic: i64 = 0;
    let statted = fstatfs(f, statfs_buf) == 0;
    if statted { for i in 4 { magic = magic | ((statfs_buf[i] as i64) << (8 * i)); } }
    var buf: u8[32] = [0; 32];
    let n = read_buf(f, buf[0], 31);
    close(f);
    var v: i64 = 0;
    var k: i64 = 0;
    while k < n && k < 10 && buf[k] >= '0' && buf[k] <= '9' {
        v = v * 10 + (buf[k] - '0');
        k += 1;
    }
    if !statted || magic != 40864 || k == 0 || k >= n || buf[k] != '\n' { return 65534; }
    overflow = v;
    return overflow;
}

var xattr_buf: u8[1028] = [0; 1028];

// The verdict on the default access list of the folder open as `fd` (an O_PATH descriptor of `path`, which
// `fgetxattr` does not take): OWN_PRIVATE when there is none, OWN_UNKNOWN when it cannot be read. The folder is opened
// again for reading (no link followed) and read only if that is the same folder (device and inode). One the caller
// may not read is read through its /proc/self/fd entry instead, and only if that entry is this very folder before and
// after the read: a /proc that is not the real one (a file system mounted over it, with folders at those names) could
// otherwise answer ENODATA for a folder that has a default access list.
fn default_acl(fd: i64, path: const u8[:]) -> i64 {
    if stat_fd(fd) != 0 { return aukio::detail_OWN_UNKNOWN; }
    let dev = stat_dev();
    let ino = stat_ino();
    var attr: u8[>..] = [];
    attr.append("system.posix_acl_default");
    attr.push(0);
    if !cstr(path) { return aukio::detail_OWN_UNKNOWN; }
    let d = fs_open(name_buf[0], o_directory() | o_nofollow() | o_common(), 0);
    if d >= 0 {
        var verdict = aukio::detail_OWN_UNKNOWN;
        if stat_fd(d) == 0 && stat_dev() == dev && stat_ino() == ino {
            let n = fgetxattr(d, attr[0], xattr_buf, 1028);
            verdict = acl_verdict(n, errno());
        }
        close(d);
        return verdict;
    }
    cstr_number("/proc/self/fd/", fd);
    if !proc_entry_is(dev, ino) { return aukio::detail_OWN_UNKNOWN; }
    let n = getxattr(name_buf[0], attr[0], xattr_buf, 1028);
    let e = errno();
    if !proc_entry_is(dev, ino) { return aukio::detail_OWN_UNKNOWN; }
    return acl_verdict(n, e);
}

// Whether the path in `name_buf`, followed, is the file of device `dev` and inode `ino`.
fn proc_entry_is(dev: u64, ino: u64) -> bool {
    return stat_name(AT_FDCWD, 0) == 0 && stat_dev() == dev && stat_ino() == ino;
}

// The verdict on a default access list read into `xattr_buf` (`n` bytes, or failed with `e`): ENODATA means none,
// ENOTSUP a file system without access lists.
fn acl_verdict(n: i64, e: i32) -> i64 {
    if n < 0 { return if e == 61 || e == 95 { aukio::detail_OWN_PRIVATE } else { aukio::detail_OWN_UNKNOWN }; }
    return aukio::detail_posix_acl(xattr_buf[..n], geteuid());
}

var link_buf: u8[4097] = [0; 4097];

// The target of the link at `path` (`aukio::read_link`), appended to `out`: 0, NOT_LINK (EINVAL: not a link), GONE
// (ENOENT, ENOTDIR), LINK_UNSUP when it fills the whole buffer (`readlink` cuts a longer target short without saying
// so, and a target of LINK_MAX + 1 bytes or more is not reported), or the failure.
fn fs_read_link(path: const u8[:], out: u8[>..]&) -> i64 {
    if !cstr(path) { return failure(36); }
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
    if !cstr(path) { return failure(36); }
    let fd = fs_open(name_buf[0], o_directory() | o_nofollow() | o_common(), 0);
    if fd < 0 {
        let e = errno();
        if e == 40 || e == 20 { return aukio::detail_FS_NOT_FOLDER; }
        if e == 2 { return aukio::detail_FS_GONE; }
        return failure(e);
    }
    return fd;
}

// Creates one folder at `path` and checks it (`fs_private_check`): 0, the system's code (positive) when something was
// already there, or the failure. `mkdir(path, 0700)` can only be narrowed by the umask, never widened, and the umask
// is never changed.
fn fs_private_dir(path: const u8[:]) -> i64 {
    if !cstr(path) { return failure(36); }
    if mkdir(name_buf[0], 448) < 0 {
        let e = errno();
        if e == 17 { return 17; }
        return failure(e);
    }
    return fs_private_check(path);
}

// Whether open folder `fd` lists nothing but `.` and `..`, reading no further than its first name.
fn listed_empty(fd: i64) -> bool {
    var names:  u8[>..]  = [];
    var bounds: i64[>..] = [];
    loop {
        let l = fs_list(fd, false, names, bounds);
        if l < 0 || bounds.len > 0 { return false; }
        if l == 0 { return true; }
    }
}

// Checks that what is at `path` now is the folder `fs_private_dir` just made, and gives it mode 0700: a folder (not a
// link: O_PATH | O_NOFOLLOW, which needs no permission on it), owned by the effective user, with at most two links
// and an empty listing (read through a descriptor of that very folder), so a folder of the user's that someone swapped
// in after the `mkdir`, with content, is refused (EPERM for another owner or kind, ENOTEMPTY for content). When the
// mode is not exactly 0700 it is set through the descriptor's own entry in /proc/self/fd, which names the folder just
// checked and never a path that could have changed; if the folder then turns out not to be empty, its old mode is put
// back. Without /proc, a folder whose mode the umask narrowed fails and stays narrower. 0 or the failure.
fn fs_private_check(path: const u8[:]) -> i64 {
    if !cstr(path) { return failure(36); }
    // O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC.
    let fd = fs_open(name_buf[0], 2097152 | o_directory() | o_nofollow() | 524288, 0);
    if fd < 0 { return failure(errno()); }
    var r = stat_fd(fd);
    if r == 0 && (kind_of(stat_mode()) != 2 || stat_uid() != geteuid()) { r = failure(1); }
    if r == 0 && stat_nlink() > 2 { r = failure(39); }
    let old = stat_mode() & 4095;
    var changed = false;
    if r == 0 && old != 448 {
        cstr_number("/proc/self/fd/", fd);
        if chmod(name_buf[0], 448) < 0 { r = failure(errno()); } else { changed = true; }
    }
    if r == 0 {
        // A readable descriptor of the same folder: "." relative to the O_PATH one.
        name_buf[0] = '.';
        name_buf[1] = 0;
        let d = fs_openat(fd, name_buf[0], o_directory() | 524288, 0);
        if d < 0 {
            r = failure(errno());
        } else {
            if !listed_empty(d) { r = failure(39); }
            close(d);
        }
        if r != 0 && changed {
            cstr_number("/proc/self/fd/", fd);
            chmod(name_buf[0], old);
        }
    }
    close(fd);
    return r;
}

// Opens or creates the lock file at `path` (O_NOFOLLOW, O_NOCTTY, mode 0600 when new), checks that it is a regular
// file of the effective user's, takes `flock(LOCK_EX | LOCK_NB)`, and checks that the path, not following a link,
// still names that file (device and inode); if not, it closes it and tries again, eight times at most. The descriptor,
// -1 when another open file holds the lock, NOT_SAME when the path kept changing, or the failure: EINVAL for something
// that is not a regular file, EACCES for another user's file.
fn fs_lock(path: const u8[:]) -> i64 {
    for tries in 8 {
        if !cstr(path) { return failure(36); }
        // O_RDWR | O_CREAT | O_NOCTTY.
        let fd = fs_open(name_buf[0], 2 | 64 | 256 | o_nofollow() | o_common(), 384);
        if fd < 0 { return failure(errno()); }
        var r = stat_fd(fd);
        if r == 0 && kind_of(stat_mode()) != 1 { r = failure(22); }
        if r == 0 && stat_uid() != geteuid() { r = failure(13); }
        if r == 0 && flock(fd, 6) < 0 {
            let e = errno();
            r = if e == 11 { -1 } else { failure(e) };
        }
        if r < 0 {
            close(fd);
            return r;
        }
        let dev = stat_dev();
        let ino = stat_ino();
        cstr(path);
        if stat_name(AT_FDCWD, 256) == 0 && stat_dev() == dev && stat_ino() == ino { return fd; }
        close(fd);
    }
    return aukio::detail_FS_NOT_SAME;
}

// Removes `path` if, not following a link, it names the file locked as `h` (device and inode): 0, GONE when it names
// nothing or something else (left in place), or the failure. `h` stays open: the caller releases it after.
fn fs_lock_remove(h: i64, path: const u8[:]) -> i64 {
    var r = stat_fd(h);
    if r != 0 { return r; }
    let dev = stat_dev();
    let ino = stat_ino();
    if !cstr(path) { return failure(36); }
    r = stat_name(AT_FDCWD, 256);
    if r != 0 {
        let e = -1000 - r;
        if e == 2 || e == 20 { return aukio::detail_FS_GONE; }
        return r;
    }
    if stat_dev() != dev || stat_ino() != ino { return aukio::detail_FS_GONE; }
    if unlinkat(AT_FDCWD as i32, name_buf[0], 0) == 0 { return 0; }
    let e = errno();
    if e == 2 { return aukio::detail_FS_GONE; }
    return failure(e);
}

// Closes a descriptor of the file-system calls.
fn fs_close(h: i64) { if h >= 0 { close(h as i32); } }

// Opens the folder that holds the last component of `path` (following links, as any path) into `parent` and puts that
// component into `name`: 0 or the failure. A path that is only slashes, or whose last component is `.` or `..`, is
// EINVAL. Trailing slashes are ignored.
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
    if !ok { return failure(36); }
    let fd = fs_open(name_buf[0], o_directory() | o_common(), 0);
    if fd < 0 { return failure(errno()); }
    parent = fd;
    name.clear();
    name.append(base);
    return 0;
}

// Opens entry `name` of folder `dir` as a folder, never following a link: the new descriptor, NOT_FOLDER (a link, a
// file or anything else), GONE, OTHER_DEVICE (the root of a mount, or a folder on another mount than `device`), or the
// failure.
fn fs_enter(dir: i64, name: const u8[:], device: u64) -> i64 {
    if !cstr(name) { return failure(36); }
    let fd = fs_openat(dir as i32, name_buf[0], o_directory() | o_nofollow() | o_common(), 0);
    if fd < 0 {
        let e = errno();
        if e == 40 || e == 20 { return aukio::detail_FS_NOT_FOLDER; }
        if e == 2 { return aukio::detail_FS_GONE; }
        return failure(e);
    }
    var root = false;
    let m = mount_of(fd, root);
    if root || m == UNKNOWN || m != device {
        close(fd);
        return aukio::detail_FS_OTHER_DEVICE;
    }
    return fd;
}

// The mount of an open folder (see `mount_of`).
fn fs_device(h: i64) -> u64 {
    var root = false;
    return mount_of(h, root);
}

// Removes entry `name` of folder `dir`, which is not a folder (a link is removed itself): 0, GONE, IS_FOLDER (a folder
// is there now), or the failure.
fn fs_unlink(dir: i64, name: const u8[:]) -> i64 {
    if !cstr(name) { return failure(36); }
    if unlinkat(dir as i32, name_buf[0], 0) == 0 { return 0; }
    let e = errno();
    if e == 2 { return aukio::detail_FS_GONE; }
    if e == 21 { return aukio::detail_FS_IS_FOLDER; }
    return failure(e);
}

// Closes folder `h` and removes the empty folder `name` of `parent`: 0, GONE, NOT_FOLDER (the folder is gone and an
// entry that is not a folder has its name now), NOT_SAME (it is not empty: entries were added after it was listed, or
// another folder has its name now), or the failure. Nothing is removed in the last three cases.
fn fs_rmdir(parent: i64, name: const u8[:], h: i64) -> i64 {
    fs_close(h);
    if !cstr(name) { return failure(36); }
    // AT_REMOVEDIR.
    if unlinkat(parent as i32, name_buf[0], 512) == 0 { return 0; }
    let e = errno();
    if e == 2 { return aukio::detail_FS_GONE; }
    if e == 20 { return aukio::detail_FS_NOT_FOLDER; }
    if e == 39 || e == 17 { return aukio::detail_FS_NOT_SAME; }
    return failure(e);
}

// Appends the names (not `.` and `..`) of one bounded read of folder `dir`'s listing to `names`, with their start and
// end in `bounds`: 1 when it read something, 0 at the end of the listing, GONE when the folder was removed after it
// was opened (ENOENT), or the failure. One `getdents64` of at most
// DENTS bytes, continuing where the descriptor's last read stopped, or from the start when `restart`.
fn fs_list(dir: i64, restart: bool, names: u8[>..]&, bounds: i64[>..]&) -> i64 {
    if dents == 0 {
        dents = malloc(DENTS as u64);
        aukio::detail_require(dents != 0, "aukio: out of memory listing a folder");
    }
    if restart && lseek(dir as i32, 0, 0) < 0 { return failure(errno()); }
    let nr: i64 = if fs_x86() { 217 } else { 61 };
    var rec: u8[512] = [0; 512];
    let n = syscall3(nr, dir, dents as i64, DENTS);
    if n < 0 {
        let e = errno();
        if e == 2 { return aukio::detail_FS_GONE; }
        return failure(e);
    }
    if n == 0 { return 0; }
    var off: i64 = 0;
    while off < n {
        // struct linux_dirent64: d_ino, d_off, d_reclen (u16 at 16), d_type, d_name (at 19, NUL-terminated).
        peek_bytes(rec[0], dents + (off as u64), 19);
        let lo: i64 = rec[16];
        let hi: i64 = rec[17];
        let reclen = lo | (hi << 8);
        if reclen < 20 || reclen > 512 || off + reclen > n { return failure(5); }
        peek_bytes(rec[0], dents + (off as u64), reclen as u64);
        var e = 19;
        while e < reclen && rec[e] != 0 { e += 1; }
        let nm = rec[19..e];
        let dot = (nm.len == 1 && nm[0] == '.') || (nm.len == 2 && nm[0] == '.' && nm[1] == '.');
        if !dot && nm.len > 0 {
            bounds.push(names.len);
            names.append(nm);
            bounds.push(names.len);
        }
        off += reclen;
    }
    return 1;
}

// A name as UTF-8 text, appended to `out`: names are bytes here already.
fn fs_name_text(name: const u8[:], out: u8[>..]&) { out.append(name); }
