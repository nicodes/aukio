namespace aukio;

// The runtime clock, in nanoseconds. With the operating-system backend (the default) it reads the monotonic clock,
// counted from the moment the backend started, and runs on its own. With the simulation backend
// (`aukio_testing::use_sim`) it is virtual: it starts at 0 and moves only when no task is ready, jumping straight to
// the earliest deadline, or when `aukio_testing::advance` steps it.
var detail_now_ns: i64 = 0;
// True while the operating-system backend drives the runtime; `aukio_testing::use_sim` turns it off.
var detail_real: bool = true;
// The operating-system clock reading that the runtime clock counts from.
var detail_epoch_ns: i64 = 0;
// True once the operating-system backend has started (first use).
var detail_os_started: bool = false;

// Brings the runtime clock up to date. A no-op on the virtual clock.
fn detail_clock_refresh() {
    if !detail_real { return; }
    if !detail_os_started { detail_os_start(); }
    detail_now_ns = aukio_sys::clock_ns() - detail_epoch_ns;
}

// Nanoseconds since the runtime started.
fn now() -> i64 {
    detail_clock_refresh();
    return detail_now_ns;
}

// The turn counter at which the clock was last read for `now_coarse`.
var detail_coarse_turn: i64 = -1;
// Turns of the scheduler so far.
var detail_turn_count: i64 = 0;

// Nanoseconds since the runtime started, read at most once per scheduler turn: the first caller in a turn reads the
// clock and later callers in the same turn get the same value. For timeouts and statistics that can be a few hundred
// microseconds off; `now` and every sleep read the clock exactly.
fn now_coarse() -> i64 {
    if detail_coarse_turn != detail_turn_count {
        detail_clock_refresh();
        detail_coarse_turn = detail_turn_count;
    }
    return detail_now_ns;
}
