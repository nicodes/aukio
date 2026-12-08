namespace aukio;

// The runtime clock, in nanoseconds. In this skeleton it is the simulated clock: it starts at 0 and moves only
// when no task is ready, jumping straight to the earliest deadline. Host clocks will be added and chosen between
// them at run time.
var detail_now_ns: i64 = 0;

// Nanoseconds since the runtime started.
fn now() -> i64 { return detail_now_ns; }
