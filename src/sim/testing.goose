namespace aukio_testing;
import src.types.types;
import src.core.state;
import src.time.clock;
import src.time.wheel;
import src.io.source;
import src.io.net;
import src.sim.pipe;

// The simulation backend and the test helpers. The backend has no operating-system calls, so it is always compiled
// in, and a test selects it at run time with `use_sim(seed)` before `aukio::run`. Goose has no nested namespaces
// (draft 42), so these names live in `aukio_testing` rather than `aukio::testing`; if Goose adds them, the rename is
// mechanical.

// Fault injection rates, in thousandths per operation. `again` makes a read or write report that nothing can move yet
// (a spurious EAGAIN), `short_io` makes it move fewer bytes than it could, and `reset` fails the stream.
struct Faults { again: i64 = 0, short_io: i64 = 0, reset: i64 = 0 }

// Two connected in-memory streams.
struct Pair { a: aukio::TcpStream, b: aukio::TcpStream }

// Selects the simulation backend and starts a new world: the virtual clock reads 0, every task, timer, wait list
// and stream is forgotten, faults are off, and the random stream is seeded. Call it before spawning tasks. The same
// seed makes the same run, byte for byte. Cells of an earlier run stay in the application's arrays; `reset` clears
// those as well.
fn use_sim(seed: i64) {
    aukio::detail_state_reset();
    aukio::detail_source_reset();
    aukio::detail_sim_reset();
    aukio::detail_now_ns = 0;
    aukio::detail_budget_limit = 128;
    aukio::detail_budget = 128;
    aukio::detail_rng_seed(seed);
}

// Starts a new world as `use_sim` does, and empties the application's task arrays as well.
fn reset<TT>(tasks: TT&, seed: i64) {
    use_sim(seed);
    const for <N, A> in fields<TT> { tasks.A.clear(); }
}

// Turns on seeded fault injection for streams and reseeds the random stream.
fn faults(seed: i64, rates: Faults) {
    aukio::detail_rng_seed(seed);
    aukio::detail_fault_again = rates.again;
    aukio::detail_fault_short = rates.short_io;
    aukio::detail_fault_reset = rates.reset;
}

// Moves the virtual clock forward by `ns` and fires the timers that come due. Tasks they wake run on the next turn.
fn advance(ns: i64) {
    aukio::detail_require(ns >= 0, "aukio_testing::advance: time does not run backwards");
    aukio::detail_now_ns += ns;
    aukio::detail_wheel_advance(aukio::detail_now_ns);
}

// Creates two connected in-memory streams whose inboxes each hold `capacity` bytes.
fn pipe(capacity: i64) -> Pair {
    var a: u64 = 0;
    var b: u64 = 0;
    aukio::detail_pipe_open(capacity, a, b);
    return Pair { aukio::TcpStream { a }, aukio::TcpStream { b } };
}

// The number of timers, wait entries, wait lists and streams the runtime holds. After every task has ended and every
// stream is closed they must all be zero (N-LEAK-1).
fn held() -> i64 {
    return aukio::detail_timer_count + aukio::detail_entry_count + aukio::detail_source_count;
}

// The number of tasks that have not finished.
fn live() -> i64 { return aukio::detail_live; }

// The number of task slots in use, finished or not, until their result is taken or they are detached.
fn slots_in_use() -> i64 {
    var n = 0;
    for h in aukio::detail_heads { if h.state != aukio::detail_FREE { n += 1; } }
    return n;
}
