namespace aukio;
import src.types.types;
import src.time.clock;
import src.time.wheel;
import src.core.state;
import src.io.source;

// The portable half of the operating-system backend: sources the application watches (descriptors, the console,
// signals, resizes), the reports the backend delivers, and the clock and waiting the scheduler loop uses. Exactly one
// of `aukio_sys` in sys/linux.goose, sys/macos.goose and sys/windows.goose is compiled in (3.12); it is the only code
// that calls the operating system. The backend calls back into `detail_os_event`, `detail_os_signal` and
// `detail_os_wake_kind` with what it found.

// The signal mask the process had when the backend started: 128 bytes, the layout of the C library's `sigset_t` on
// Linux (the first four bytes are the whole mask on macOS). Code that starts a child process restores it there.
struct SignalMask { bytes: u8[128] = [0; 128] }

// Tasks waiting on operating-system sources, readers of the console and readers of the resize event.
var detail_os_waiting: i64 = 0;
// Set when a source, signal, resize or console reported something, or a task called `wake_host`; `wait_until` returns early.
var detail_host_woke:       bool = false;
var detail_waiting_console: i64  = 0;
var detail_waiting_resize:  i64  = 0;
// The singleton source of each signal number (0 until first used), and the Windows resize source.
var detail_signal_handles: u64[65] = [0; 65];
var detail_resize_handle:  u64     = 0;
var detail_orig_mask:      u8[128] = [0; 128];
// Turns of the scheduler since the operating system was last polled.
var detail_turns_since_poll: i64 = 0;

// Starts the backend: the clock epoch, the operating system's queue, and the mask the process had.
fn detail_os_start() {
    detail_os_started = true;
    aukio_sys::init();
    detail_epoch_ns = aukio_sys::clock_ns();
    aukio_sys::original_signal_mask(detail_orig_mask);
}

fn detail_os_ensure() {
    if !detail_os_started { detail_os_start(); }
}

// Forgets the operating-system sources and selects the backend again; the clock restarts at 0.
fn detail_os_reset() {
    detail_os_waiting = 0;
    detail_host_woke = false;
    detail_waiting_console = 0;
    detail_waiting_resize = 0;
    for i in 65 { detail_signal_handles[i] = 0; }
    detail_resize_handle = 0;
    detail_turns_since_poll = 0;
    if detail_os_started { detail_epoch_ns = aukio_sys::clock_ns(); }
}

// The signal mask the process had when Aukio started. Aukio blocks a signal only while a task waits for it, and
// restores the previous state afterwards; a child process that must not inherit a changed mask restores this one.
fn original_signal_mask() -> SignalMask {
    detail_os_ensure();
    return SignalMask { detail_orig_mask };
}

// ---- sources ----

// Starts watching the descriptor `fd` (Unix) for readiness. Aukio does not own the descriptor: close it yourself
// after `unwatch`. A descriptor the system cannot poll, such as a regular file, is always ready. Stops the program
// when the descriptor cannot be watched.
fn watch_fd(fd: i32) -> Source {
    detail_os_ensure();
    let i = detail_source_alloc(detail_SOURCE_WATCH, 0);
    let handle = detail_source_handle(i);
    detail_sources[i].fd = fd;
    let r = aukio_sys::source_add(fd, handle);
    if r == 1 {
        detail_sources[i].always = true;
    } else if r != 0 {
        detail_source_release(i);
        detail_require(r != 3, "aukio::watch_fd: descriptors are for Linux and macOS; on Windows wait for the console with watch_console");
        detail_require(false, "aukio::watch_fd: the descriptor cannot be watched (on macOS it must be the terminal's own descriptor, such as stdin, never one opened from /dev/tty; the same descriptor cannot be watched twice)");
    }
    return Source { handle };
}

// Starts watching the console's input (Windows). Wait for it with `aukio::readable`; the task that wakes must read
// and discard every pending console record (`ReadConsoleInputW`), focus, mouse and resize records included, before it
// waits again, because a console stays signalled until its records are read. Stops the program on other systems.
fn watch_console() -> Source {
    detail_os_ensure();
    let h = aukio_sys::console_handle();
    detail_require(h >= 0, "aukio::watch_console: there is no console input to watch (it is Windows only; on Unix use watch_fd(0))");
    let i = detail_source_alloc(detail_SOURCE_CONSOLE, 0);
    detail_sources[i].fd = h;
    return Source { detail_source_handle(i) };
}

// Stops watching. A task still waiting on the source is woken with `Err.Reset`; later use of the handle stops the
// program. The descriptor itself stays open.
fn unwatch(src: Source) {
    let i = detail_source_check(src.source);
    detail_require(detail_sources[i].kind == detail_SOURCE_WATCH || detail_sources[i].kind == detail_SOURCE_CONSOLE,
                   "aukio::unwatch: not a watched descriptor or console");
    detail_source_update(i, detail_FAILED, 0);
    if detail_sources[i].kind == detail_SOURCE_WATCH { aukio_sys::source_remove(detail_sources[i].fd); }
    detail_source_release(i);
}

// The handle of the one source for signal `signo`.
fn detail_signal_source(signo: i32) -> u64 {
    detail_require(signo >= 1 && signo <= 64, "aukio::signal: not a signal number");
    detail_os_ensure();
    let k = signo as i64;
    if detail_signal_handles[k] == 0 {
        let i = detail_source_alloc(detail_SOURCE_SIGNAL, 0);
        detail_sources[i].fd = k;
        detail_signal_handles[k] = detail_source_handle(i);
    }
    return detail_signal_handles[k];
}

// The handle of the source `aukio::resized` waits on: the window-size signal on Unix, the console's own event on Windows.
fn detail_resize_source() -> u64 {
    detail_os_ensure();
    let sig = aukio_sys::resize_signal();
    if sig > 0 { return detail_signal_source(sig); }
    if detail_resize_handle == 0 {
        let i = detail_source_alloc(detail_SOURCE_RESIZE, 0);
        detail_resize_handle = detail_source_handle(i);
    }
    return detail_resize_handle;
}

// ---- arming ----

// A task starts waiting on source `si`: tell the backend what to report. A watched descriptor is armed one-shot, so a
// report disarms it; a signal is blocked from now until the wait ends.
fn detail_os_arm(si: i64, reader: bool) {
    let s .= detail_sources[si];
    detail_require(reader || s.kind == detail_SOURCE_WATCH || s.kind == detail_SOURCE_SOCKET || s.kind == detail_SOURCE_OSPIPE,
                   "aukio: only a watched descriptor, a stream or a pipe can be waited on for writing");
    detail_os_waiting += 1;
    if s.kind == detail_SOURCE_WATCH {
        aukio_sys::source_arm(s.fd, detail_source_handle(si), s.has_reader, s.has_writer);
    } else if s.kind == detail_SOURCE_SIGNAL {
        aukio_sys::signal_begin(s.fd as i32);
    } else if s.kind == detail_SOURCE_CONSOLE {
        detail_waiting_console += 1;
    } else if s.kind == detail_SOURCE_RESIZE {
        detail_waiting_resize += 1;
        aukio_sys::resize_begin();
    } else if s.kind == detail_SOURCE_PROC {
        aukio_sys::proc_arm(s.fd, detail_source_handle(si));
    }
}

// A wait on source `si` ended, by a report, a cancel or a kill.
fn detail_os_disarm(si: i64, reader: bool) {
    let s .= detail_sources[si];
    detail_os_waiting -= 1;
    if s.kind == detail_SOURCE_SIGNAL {
        aukio_sys::signal_end(s.fd as i32);
    } else if s.kind == detail_SOURCE_CONSOLE {
        detail_waiting_console -= 1;
    } else if s.kind == detail_SOURCE_RESIZE {
        detail_waiting_resize -= 1;
        aukio_sys::resize_end();
    } else if s.kind == detail_SOURCE_PROC {
        aukio_sys::proc_disarm(s.fd);
    }
}

// ---- reports from the backend ----

// Wakes the reader and the writer of source `i` that `bits` satisfy, then arms a watched descriptor again for the
// direction that still waits (a report disarms the whole one-shot registration).
fn detail_os_deliver(i: i64, bits: u8) {
    detail_host_woke = true;
    let s .= detail_sources[i];
    if s.has_reader && bits & (detail_READABLE | detail_READ_CLOSED | detail_FAILED) != 0 {
        let t = s.reader;
        let idx = s.reader_index;
        detail_wake(t, Event.Ready { idx, bits }, -1);
    }
    if s.has_writer && bits & (detail_WRITABLE | detail_WRITE_CLOSED | detail_FAILED) != 0 {
        let t = s.writer;
        let idx = s.writer_index;
        detail_wake(t, Event.Ready { idx, bits }, -1);
    }
    if s.kind == detail_SOURCE_WATCH && (s.has_reader || s.has_writer) {
        aukio_sys::source_arm(s.fd, detail_source_handle(i), s.has_reader, s.has_writer);
    }
}

// The backend found `bits` for the source with this handle. An event for a source freed since, or whose slot was
// reused, is stale and dropped.
fn detail_os_event(handle: u64, bits: u8) {
    let i = (handle & 4294967295) as i64;
    if i >= detail_sources.len { return; }
    if !detail_sources[i].used || detail_sources[i].generation != ((handle >> 32) as! u32) { return; }
    let kind = detail_sources[i].kind;
    if kind == detail_SOURCE_SOCKET || kind == detail_SOURCE_LISTENER || kind == detail_SOURCE_OSPIPE {
        // Sockets and pipes are edge triggered: the report only sets the cached bits, and the tasks they satisfy wake.
        detail_host_woke = true;
        detail_source_update(i, bits, 0);
        return;
    }
    detail_os_deliver(i, bits);
}

// The backend saw signal `signo`.
fn detail_os_signal(signo: i32) {
    if signo < 1 || signo > 64 { return; }
    let h = detail_signal_handles[signo as i64];
    if h != 0 { detail_os_event(h, detail_READABLE); }
}

// The backend saw the console become readable (kind console) or resized (kind resize): wake the readers of every
// source of that kind.
fn detail_os_wake_kind(kind: u8) {
    var i = 0;
    while i < detail_sources.len {
        if detail_sources[i].used && detail_sources[i].kind == kind && detail_sources[i].has_reader {
            detail_os_deliver(i, detail_READABLE);
        }
        i += 1;
    }
}

// ---- polling and waiting ----

// Polls the operating system without waiting, wakes what it reports, and fires the timers that are due.
fn detail_os_poll_now() {
    if !detail_real { return; }
    detail_os_ensure();
    detail_turns_since_poll = 0;
    aukio_sys::wait(0);
    detail_clock_refresh();
    detail_wheel_advance(detail_now_ns);
}

// Waits in the operating system until `until` on the runtime clock (or for ever when it is NO_DEADLINE) or until it
// reports something, wakes what it reports, and fires the timers that are due. The wait ends on the dot: the backend
// arms a timer for exactly `until`.
fn detail_os_block(until: i64) {
    detail_os_ensure();
    detail_turns_since_poll = 0;
    var os_until = NO_DEADLINE;
    if until != NO_DEADLINE { os_until = until + detail_epoch_ns; }
    aukio_sys::wait(os_until);
    detail_clock_refresh();
    detail_wheel_advance(detail_now_ns);
}

// Copies all of `src` to the front of `dst` with the C library's memmove, which handles overlap (a move within one
// buffer works). `dst` must be at least as long as `src`. Much faster than a loop: use it for request and response bodies.
fn copy_bytes(dst: u8[:], src: const u8[:]) {
    detail_require(dst.len >= src.len, "aukio::copy_bytes: the destination is shorter than the source");
    if src.len == 0 { return; }
    aukio_sys::copy(dst[0], src[0], src.len);
}

// The index of the first byte equal to `c` in `hay` at or after `from`, or -1. Uses the C library's memchr where there is
// one (about a tenth of the instructions of a loop on a long head).
fn find_byte(hay: const u8[:], from: i64, c: u8) -> i64 {
    if from >= hay.len { return -1; }
    if aukio_sys::HAS_MEMCHR { return aukio_sys::find(hay[0], hay[0], hay[from], c, hay.len - from); }
    var i = from;
    while i < hay.len {
        if hay[i] == c { return i; }
        i += 1;
    }
    return -1;
}
