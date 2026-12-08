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
    fn getpid() -> i32;
    fn kqueue() -> i32;
    fn kevent_change(kq: i32, changes: u8[64]&, nchanges: i32, events: u64, nevents: i32, timeout: u64) -> i32 = "kevent";
    fn kevent_wait(kq: i32, changes: u64, nchanges: i32, events: u8[2048]&, nevents: i32, timeout: Timespec&) -> i32 = "kevent";
    fn kevent_forever(kq: i32, changes: u64, nchanges: i32, events: u8[2048]&, nevents: i32, timeout: u64) -> i32 = "kevent";
    fn sigprocmask(how: i32, set: u8[128]&, old: u8[128]&) -> i32;
    fn sigprocmask_get(how: i32, set: u64, old: u8[128]&) -> i32 = "sigprocmask";
    fn signal(sig: i32, handler: u64) -> u64;
    fn sigpending(set: u8[128]&) -> i32;
    fn sigwait(set: u8[128]&, sig: i32&) -> i32;
    fn clock_gettime_nsec_np(id: i32) -> u64;
    fn __error() -> u64;
    fn peek_i32(dst: i32&, src: u64, n: u64) -> u64 = "memcpy";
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
var events_buf: u8[2048] = [0; 2048];
var change_buf: u8[64]   = [0; 64];
var mask_buf:   u8[128]  = [0; 128];
var old_buf:    u8[128]  = [0; 128];

fn errno() -> i32 {
    var e: i32 = -1;
    peek_i32(e, __error(), 4);
    return e;
}

fn put_le(b: u8[64]&, off: i64, v: u64, n: i64) { for i in n { b[off + i] = ((v >> (8 * i)) & 255) as! u8; } }
fn get_le(b: u8[2048]&, off: i64, n: i64) -> u64 { var v: u64 = 0; for i in n { v = v | ((b[off + i] as u64) << (8 * i)); } return v; }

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
        n = kevent_wait(kq, 0, 0, events_buf, 64, zero);
    } else if until == aukio::NO_DEADLINE {
        n = kevent_forever(kq, 0, 0, events_buf, 64, 0);
    } else {
        var d = until - clock_ns();
        if d < 0 { d = 0; }
        var ts = Timespec { d / 1000000000, d % 1000000000 };
        n = kevent_wait(kq, 0, 0, events_buf, 64, ts);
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
