namespace aukio_sys;
import std;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.os;

// The Windows backend. Until its reactor lands it offers the clock and waiting only: timers work at the precision of the
// system sleep, and descriptors, the console and signals are not supported.
extern "kernel32" {
    fn GetCurrentProcessId() -> u32;
}

// The operating system this backend is for.
fn os() -> const u8[:] { return "windows"; }

// The process id, read through the operating system library.
fn process_id() -> i64 { return GetCurrentProcessId(); }

// Monotonic nanoseconds.
fn clock_ns() -> i64 { return os::clock_ns(); }

// Starts the backend.
fn init() {}

// Copies out the signal mask the process had when the backend started.
fn original_signal_mask(out: u8[128]&) { for i in 128 { out[i] = 0; } }

// There is no descriptor support yet.
fn source_add(fd: i64, handle: u64) -> i32 { return -1; }
fn source_arm(fd: i64, handle: u64, reading: bool, writing: bool) {}
fn source_remove(fd: i64) {}
fn console_handle() -> i64 { return -1; }
fn signal_begin(signo: i32) {}
fn signal_end(signo: i32) {}
fn resize_signal() -> i32 { return 0; }

// Waits until the clock reads `until`, or polls when it already does.
fn wait(until: i64) {
    let now = os::clock_ns();
    if until == aukio::NO_DEADLINE || until <= now { return; }
    os::sleep_ms((until - now + 999999) / 1000000);
}
