namespace aukio;

// The runtime clock, in nanoseconds. Until the operating-system backends land it is the simulation backend's
// virtual clock: it starts at 0 and moves only when no task is ready, jumping straight to the earliest deadline, or
// when `aukio_testing::advance` steps it.
var detail_now_ns: i64 = 0;

// Nanoseconds since the runtime started.
fn now() -> i64 { return detail_now_ns; }
