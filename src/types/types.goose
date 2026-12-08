namespace aukio;

// The types every task shares. These are the M0 skeleton shapes: they are enough to run the documented
// examples on the simulated clock, and M1 replaces them with the full wait protocol.

// A deadline that never arrives.
let NO_DEADLINE: i64 = 9223372036854775807;

// What a task asks to wait for when it yields. `deadline` is in nanoseconds on the runtime clock.
struct Waits { deadline: i64 = 9223372036854775807 }

// What wakes a task: `Start` for the first resume, `Ready` when its wait is over, `Timeout` when a deadline passed.
enum Event { Start, Ready, Timeout }

// Names one spawned task of kind `T` (the coroutine's frame type).
struct Handle<T> { index: u32, generation: u32 }

// One task: the coroutine frame plus the runtime's bookkeeping. 0 is new, 1 waiting, 2 finished, 3 result taken.
struct Cell<T> { frame: T, state: u8 = 0, deadline: i64 = 9223372036854775807, detached: bool = false }

// What a failed operation reports.
enum Err { Ok, Again, Closed, Unsupported }

// The result of `aukio_timeout`: the child frame as it stopped, and whether it finished before the deadline.
struct Timed<T> { child: T, finished: bool }

// The result of `aukio_select2`: which child finished first (0 or 1) and both frames as they stopped.
struct Sel2<A, B> { which: i64, a: A, b: B }

// What `aukio_recv` returns: `ok` is false when the channel is closed and drained.
struct Recv<T> { ok: bool, value: T }
