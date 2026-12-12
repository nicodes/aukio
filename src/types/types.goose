namespace aukio;

// The types every task shares.

// A deadline that never arrives. A task that yields it waits for its interests only.
let NO_DEADLINE: i64 = 9223372036854775807;

// One thing a task waits for. A task names up to eight of them in `Waits`.
enum Interest {
    // A source has data to read, or has been closed or failed.
    Readable { source: u64 },
    // A source accepts data, or has been closed or failed.
    Writable { source: u64 },
    // Another task finishes. `token` is the untyped name of the awaited task.
    Task { token: u64 },
    // A wait list is woken: a channel, a notify, a oneshot or any other app-placed primitive.
    List { list: u32 },
    // Run again on a later turn: a voluntary yield.
    Now,
}

// What a task asks for when it yields: up to eight interests and an optional deadline in nanoseconds on the
// runtime clock.
struct Waits { items: Interest[..8] = [], deadline: i64 = NO_DEADLINE }

// What a task is resumed with.
enum Event {
    // The first resume of a task. Goose drops the value of the first resume, so no task ever sees it.
    Start,
    // The interest at `index` fired. `readiness` carries the read, write, hangup and error bits for a source, 0 for
    // a normal wake and 1 for a joined task that was killed.
    Ready { index: u8, readiness: u8 },
    // The deadline passed first.
    Timeout,
    // The task was asked to stop. Delivered once.
    Cancel,
}

// Names one spawned task of kind `T` (the coroutine's frame type). A handle is a flat value: copy it, store it
// anywhere, send it through a channel. A handle that is never taken or detached keeps its slot.
struct Handle<T> { index: u32, generation: u32 }

// One task kind's storage: the application's task table holds one `Cell<T>[>..]` array per coroutine type. The
// runtime keeps the bookkeeping outside the cell, so a cell is exactly its frame.
struct Cell<T> { frame: T }

// What a failed operation reports.
enum Err {
    Ok,
    Closed,
    Reset,
    Refused,
    TimedOut,
    Cancelled,
    Again,
    AddrInUse,
    AddrNotAvailable,
    NotFound,
    PermissionDenied,
    TooManyFiles,
    Invalid,
    Unsupported,
    Os { code: i32 },
}

// The result of `aukio::timeout`: the child frame as it stopped, and whether it finished before the deadline.
struct Timed<T> { child: T, finished: bool }

// The result of `aukio::select2`: which child finished first (0 or 1) and both frames as they stopped.
struct Sel2<A, B> { which: i64, a: A, b: B }

// The result of `aukio::select3`: which child finished first (0, 1 or 2) and the three frames as they stopped.
struct Sel3<A, B, C> { which: i64, a: A, b: B, c: C }

// The result of `aukio::join2`: both children, finished.
struct Join2<A, B> { a: A, b: B }

// The result of `aukio::join3`: all three children, finished.
struct Join3<A, B, C> { a: A, b: B, c: C }

// What `aukio::recv` and `aukio::recv_once` return: `ok` is false when the channel is closed and drained.
struct Recv<T> { ok: bool, value: T }

// How `aukio::next_tick` treats ticks that were missed: `Burst` fires them back to back, `Delay` restarts the
// period from now and `Skip` jumps to the next tick on the original grid.
enum Missed { Burst, Delay, Skip }

// What `aukio::read` and `aukio::write` return: the error and the number of bytes moved.
struct Io { n: i64, err: Err }

// What `aukio::read_until` and `aukio::read_line` return. With `Err.Ok`: a whole message of `n` bytes when `delimited`
// (the delimiter is consumed, not copied); the last `n` bytes of the stream, which ended without a delimiter, when not
// delimited and `n` is more than 0; the end of the stream when `n` is 0. With `Err.Invalid`: a part of a message longer
// than the buffer, `n` bytes of it; `delimited` is false while more parts follow and true on the last part (also
// false on a last part cut off by the end of the stream, which the next call reports). Only `Err.Ok` with
// `delimited` true is a whole message: skip the parts of an oversized one up to and including its last part.
struct Line { err: Err, n: i64, delimited: bool }
