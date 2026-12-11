namespace aukio_sys;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.os;

// The Windows backend. There is no thread and no socket yet: the loop waits with `WaitForMultipleObjects` on the
// console input handle (only while a task waits on it) and on one one-shot high-resolution waitable timer, armed with
// a relative due time for the exact earliest deadline. That timer needs Windows 10 version 1803; on older systems
// the backend falls back to a millisecond timeout with `timeBeginPeriod(1)`, which misses the 60 Hz target by a
// small margin. A console stays signalled until its records are read, so the task that waits on it reads them all
// (`aukio::watch_console` explains). Resizes are noticed as a change of the console's window size whenever the loop
// wakes, and every 50 ms while only a resize is awaited.

extern "kernel32" {
    fn memmove_raw(dst: u8&, src: const u8&, n: u64) = "RtlMoveMemory";
    fn GetCurrentProcessId() -> u32;
    fn QueryPerformanceCounter(v: i64&) -> i32;
    fn QueryPerformanceFrequency(v: i64&) -> i32;
    fn CreateWaitableTimerExW(attrs: u64, name: u64, flags: u32, access: u32) -> u64;
    fn SetWaitableTimer(h: u64, due: i64&, period: i32, completion: u64, arg: u64, resume: i32) -> i32;
    fn WaitForMultipleObjects(n: u32, hs: u64[2]&, all: i32, ms: u32) -> u32;
    fn GetStdHandle(n: u32) -> u64;
    fn GetConsoleMode(h: u64, mode: u32&) -> i32;
    fn GetConsoleScreenBufferInfo(h: u64, info: u8[32]&) -> i32;
    fn Sleep(ms: u32);
}
extern "winmm" {
    fn timeBeginPeriod(ms: u32) -> u32;
}

let INFINITE: u32 = 4294967295;
// How often a pure resize wait looks at the console's size.
let RESIZE_POLL_NS: i64 = 50000000;

var freq:      i64    = 1;
var timer:     u64    = 0;
var console:   u64    = 0;
var last_size: i64    = 0;
var screen:    u64    = 0;
var handles:   u64[2] = [0, 0];
var info_buf:  u8[32] = [0; 32];

// The operating system this backend is for.
fn os() -> const u8[:] { return "windows"; }

// The process id, read through the operating system library.
fn process_id() -> i64 { return GetCurrentProcessId(); }

// Monotonic nanoseconds from the performance counter.
fn clock_ns() -> i64 {
    var c: i64 = 0;
    QueryPerformanceCounter(c);
    return (c / freq) * 1000000000 + (c % freq) * 1000000000 / freq;
}

fn u16at(off: i64) -> i64 {
    let lo = info_buf[off] as i64;
    let hi = info_buf[off + 1] as i64;
    return lo | (hi << 8);
}

// The console window's size, packed as width * 65536 + height, plus the buffer's, or 0 without a console.
fn console_size() -> i64 {
    if screen == 0 { return 0; }
    if GetConsoleScreenBufferInfo(screen, info_buf) == 0 { return 0; }
    // CONSOLE_SCREEN_BUFFER_INFO: dwSize (x, y), cursor, attributes, then the window rectangle (left, top, right, bottom).
    let bx = u16at(0);
    let by = u16at(2);
    let w = u16at(14) - u16at(10) + 1;
    let h = u16at(16) - u16at(12) + 1;
    return ((bx * 65536 + by) * 4294967296) + (w * 65536 + h);
}

// Starts the backend: the counter's frequency, the high-resolution timer (or the fallback) and the console handle.
fn init() {
    QueryPerformanceFrequency(freq);
    timer = CreateWaitableTimerExW(0, 0, 2, 2031619);
    if timer == 0 { timeBeginPeriod(1); }
    let h = GetStdHandle(4294967286);
    var mode: u32 = 0;
    if h != 0 && h != 18446744073709551615 && GetConsoleMode(h, mode) != 0 { console = h; }
    // The size comes from the screen buffer, which standard output (not input) names.
    let o = GetStdHandle(4294967285);
    if o != 0 && o != 18446744073709551615 && GetConsoleMode(o, mode) != 0 { screen = o; }
    last_size = console_size();
}

// There is no signal mask on Windows.
fn original_signal_mask(out: u8[128]&) { for i in 128 { out[i] = 0; } }

// ---- sources ----

// File descriptors are a Unix idea: use `watch_console`.
fn source_add(fd: i64, handle: u64) -> i32 { return 3; }
// Nothing to arm: there are no watched descriptors on Windows.
fn source_arm(fd: i64, handle: u64, reading: bool, writing: bool) {}

// Nothing to remove: there are no watched descriptors on Windows.
fn source_remove(fd: i64) {}

// The console input handle, or -1 when standard input is not a console.
fn console_handle() -> i64 {
    if console == 0 { return -1; }
    return console as i64;
}

// Signals are not supported on Windows yet: waiting for one aborts with that message.
fn signal_begin(signo: i32) { aukio::detail_require(false, "aukio::signal: signals are not supported on Windows yet"); }
// A signal wait cannot begin on Windows, so there is none to end.
fn signal_end(signo: i32) {}

// Windows has no window-size signal; `aukio::resized` watches the console instead.
fn resize_signal() -> i32 { return 0; }

// A task starts waiting for a resize: remember the size it is judged against.
fn resize_begin() { last_size = console_size(); }

// A task stopped waiting for a resize: nothing to release.
fn resize_end() {}

// Reports a resize when the console's size differs from the one last seen.
fn check_resize() {
    let size = console_size();
    if size != last_size {
        last_size = size;
        aukio::detail_os_wake_kind(aukio::detail_SOURCE_RESIZE);
    }
}

// ---- waiting ----

// Waits until the clock reads `until` (an absolute reading of `clock_ns`; any reading in the past polls without
// waiting; NO_DEADLINE waits for ever) or until the console reports input, and reports what it found.
fn wait(until: i64) {
    var d: i64 = -1;
    if until != aukio::NO_DEADLINE {
        d = until - clock_ns();
        if d < 0 { d = 0; }
    }
    let console_waits = aukio::detail_waiting_console > 0 && console != 0;
    // With no console wait to wake it, a resize wait looks at the size on a short timer.
    if aukio::detail_waiting_resize > 0 && !console_waits && (d < 0 || d > RESIZE_POLL_NS) { d = RESIZE_POLL_NS; }
    var n:          u32 = 0;
    var console_at: u32 = 99;
    if console_waits {
        handles[0] = console;
        console_at = 0;
        n = 1;
    }
    var ms: u32 = INFINITE;
    if d == 0 {
        ms = 0;
    } else if d > 0 {
        if timer != 0 {
            var due: i64 = 0 - (d / 100);
            if due == 0 { due = -1; }
            SetWaitableTimer(timer, due, 0, 0, 0, 0);
            handles[n] = timer;
            n += 1;
        } else {
            ms = ((d + 999999) / 1000000) as! u32;
        }
    }
    var r: u32 = 258;
    if n == 0 {
        // Nothing to wait on but time: only the fallback gets here with a timeout, a poll with none.
        if ms != 0 && ms != INFINITE { Sleep(ms); }
        if ms == INFINITE { Sleep(1); }
    } else {
        r = WaitForMultipleObjects(n, handles, 0, ms);
    }
    if console_at == 0 && r == 0 { aukio::detail_os_wake_kind(aukio::detail_SOURCE_CONSOLE); }
    if aukio::detail_waiting_resize > 0 { check_resize(); }
}

// ---- sockets ----
//
// Windows TCP is not implemented yet. The functions exist so that the portable code type-checks against every backend;
// each reports `UNSUPPORTED`, and `aukio::tcp_listen` and `aukio::tcp_socket` return `Err.Unsupported`.

let UNSUPPORTED: i64 = -999;

// The error a failed call reports, by system error code.
fn err_of(e: i32) -> aukio::Err { return aukio::Err.Os { e }; }

// Whether `accept` failing with this code concerns one connection rather than the listener: never, until sockets exist.
fn accept_retry(e: i32) -> bool { return false; }

// Not implemented: every socket call reports `UNSUPPORTED`.
fn sock_open(v6: bool) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_listen(fd: i64, v6: bool, ip: u8[16]&, port: i64, backlog: i64, reuse_port: bool) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_connect(fd: i64, v6: bool, ip: u8[16]&, port: i64) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_register(fd: i64, handle: u64) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_unregister(fd: i64) {}

// Not implemented.
fn sock_accept(fd: i64, ip: u8[16]&, port: i64&, v6: bool&) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_recv(fd: i64, buf: u8&, n: i64) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_peek(fd: i64, buf: u8&, n: i64) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_send(fd: i64, buf: const u8&, n: i64) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_shutdown_write(fd: i64) {}

// Not implemented.
fn sock_close(fd: i64) {}

// Not implemented: no connection attempt can have left an error.
fn sock_so_error(fd: i64) -> i32 { return 0; }

// Not implemented.
fn sock_nodelay(fd: i64, on: bool) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_name(fd: i64, peer: bool, ip: u8[16]&, port: i64&, v6: bool&) -> i64 { return UNSUPPORTED; }

// Copies `n` bytes from `src` to `dst`, which may overlap: RtlMoveMemory. Goose has no bulk copy, and a byte loop costs
// about ten instructions a byte (draft 71).
fn copy(dst: u8&, src: const u8&, n: i64) { memmove_raw(dst, src, n as u64); }

// Whether `find` is bound to the C library's memchr. Not on Windows, where `aukio::find_byte` loops.
let HAS_MEMCHR: bool = false;

fn find(base: const u8&, first: u8, start: const u8&, c: u8, n: i64) -> i64 { return -1; }
