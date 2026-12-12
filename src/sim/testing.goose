namespace aukio_testing;
import src.types.types;
import src.core.state;
import src.time.clock;
import src.time.wheel;
import src.io.source;
import src.io.net;
import src.sim.pipe;
import src.sim.net;
import src.io.arena;
import src.proc.command;
import src.proc.pipe;
import src.proc.process;
import src.sim.process;

// The simulation backend and the test helpers. The backend has no operating-system calls, so it is always compiled
// in, and a test selects it at run time with `use_sim(seed)` before `aukio::run`. Goose has no nested namespaces
// (draft 42), so these names live in `aukio_testing` rather than `aukio::testing`; if Goose adds them, the rename is
// mechanical.

// Fault injection rates, in thousandths per operation. `again` makes a read or write report that nothing can move yet
// (a spurious EAGAIN), `short_io` makes it move fewer bytes than it could, and `reset` fails the stream. The rest are
// for listeners and connects: `no_files` makes an accept fail with `Err.TooManyFiles` (the connection stays queued),
// `aborted` drops a queued connection as if the peer gave up before accept, `refused` and `timed_out` fail a connect
// with `Err.Refused` and `Err.TimedOut`, and `connect_delay_ms` makes every connect take a random time up to that many
// milliseconds of virtual time.
struct Faults {
    again:    i64 = 0, short_io: i64 = 0, reset: i64 = 0,
    no_files: i64 = 0, aborted: i64 = 0, refused: i64 = 0, timed_out: i64 = 0, connect_delay_ms: i64 = 0,
}

// Two connected in-memory streams.
struct Pair { a: aukio::TcpStream, b: aukio::TcpStream }

// Selects the simulation backend and starts a new world: the virtual clock reads 0, every task, timer, wait list
// and stream is forgotten, faults are off, and the random stream is seeded. Call it before spawning tasks. The same
// seed makes the same run, byte for byte. Cells of an earlier run stay in the application's arrays; `reset` clears
// those as well.
fn use_sim(seed: i64) {
    aukio::detail_proc_reset();
    aukio::detail_real = false;
    aukio::detail_os_reset();
    aukio::detail_state_reset();
    aukio::detail_source_reset();
    aukio::detail_sim_reset();
    aukio::detail_sim_net_reset();
    aukio::detail_children_reset();
    aukio::detail_now_ns = 0;
    aukio::detail_budget_limit = 128;
    aukio::detail_budget = 128;
    aukio::detail_rng_seed(seed);
}

// Selects the operating-system backend (the default) and starts a new world: the clock reads 0 from now on, and every
// task, timer, wait list and source is forgotten. Call it before spawning tasks, after a test used the simulation.
fn use_os() {
    aukio::detail_proc_reset();
    aukio::detail_real = true;
    aukio::detail_state_reset();
    aukio::detail_source_reset();
    aukio::detail_sim_reset();
    aukio::detail_sim_net_reset();
    aukio::detail_children_reset();
    aukio::detail_os_reset();
    aukio::detail_now_ns = 0;
    aukio::detail_budget_limit = 128;
    aukio::detail_budget = 128;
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
    aukio::detail_fault_accept = rates.no_files;
    aukio::detail_fault_abort = rates.aborted;
    aukio::detail_fault_refuse = rates.refused;
    aukio::detail_fault_timeout = rates.timed_out;
    aukio::detail_fault_delay = rates.connect_delay_ms;
}

// Sets how many bytes each direction of a connection made by `aukio::connect`, and each pipe of a scripted child
// started afterwards, holds (the default is 16384). A small capacity makes writers wait for readers, as a full socket
// buffer or pipe does.
fn stream_capacity(bytes: i64) {
    aukio::detail_require(bytes > 0, "aukio_testing::stream_capacity: the capacity must be positive");
    aukio::detail_sim_capacity = bytes;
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

// Writes as much of `data` as the stream accepts, without waiting: for test code that runs outside any task and plays one
// end of a connection (a client driving a server under test). `n` is the number of bytes moved, `Err.Again` means the
// peer's buffer is full, and `Err.Closed` that the peer closed. Works on either backend, but waiting for room needs a task.
fn write(stream: aukio::TcpStream, data: const u8[:]) -> aukio::Io {
    return aukio::detail_stream_try_write(stream.source, data);
}

// Reads what is available into `out`, without waiting: the counterpart of `write`. `n` is 0 with `Err.Ok` at end of file
// and `Err.Again` when nothing can be read yet. Run the tasks (`aukio::poll`) between calls to let the other end move.
fn read(stream: aukio::TcpStream, out: u8[:]) -> aukio::Io {
    return aukio::detail_stream_try_read(stream.source, out);
}

// The number of timers, wait entries, wait lists, streams, pipes, child records and commands the runtime holds. After
// every task has ended, every stream and pipe is closed and every child released, they must all be zero (N-LEAK-1).
fn held() -> i64 {
    return aukio::detail_timer_count + aukio::detail_entry_count + aukio::detail_source_count + aukio::detail_proc_count +
           aukio::detail_cmd_count;
}

// The number of tasks that have not finished.
fn live() -> i64 { return aukio::detail_live; }

// The number of task slots in use, finished or not, until their result is taken or they are detached.
fn slots_in_use() -> i64 {
    var n = 0;
    for h in aukio::detail_heads { if h.state != aukio::detail_FREE { n += 1; } }
    return n;
}

// Checks the runtime's own bookkeeping and aborts with a message on the first inconsistency: a waiting task has a
// registration, no other task has one, every timer and wait entry belongs to a registration (or a cancel grace), and
// the count of unfinished tasks is right. Cheap enough to call after every poll in a test.
fn check_invariants() {
    var timers = 0;
    var entries = 0;
    var unfinished = 0;
    var graces = 0;
    // Scripted children's output and exit timers belong to no task.
    for o in aukio::detail_sim_outs { if o.timer >= 0 { graces += 1; } }
    for sc in aukio::detail_scripts { if sc.exit_timer >= 0 { graces += 1; } }
    for slot in aukio::detail_heads.len {
        let h = aukio::detail_heads[slot];
        if h.state == aukio::detail_FREE { continue; }
        if h.state != aukio::detail_DONE { unfinished += 1; }
        if h.state == aukio::detail_WAITING {
            aukio::detail_require(h.regs.len > 0, "invariant: a waiting task has nothing that can wake it");
        } else {
            aukio::detail_require(h.regs.len == 0, "invariant: a task that is not waiting still has registrations");
        }
        if h.grace >= 0 { graces += 1; }
        for i in h.regs.len {
            if h.regs[i].kind == aukio::detail_R_TIMER { timers += 1; }
            else if h.regs[i].kind == aukio::detail_R_WAIT { entries += 1; }
        }
    }
    aukio::detail_require(unfinished == aukio::detail_live, "invariant: the live task count is wrong");
    aukio::detail_require(timers + graces == aukio::detail_timer_count, "invariant: a timer belongs to no task");
    aukio::detail_require(entries == aukio::detail_entry_count, "invariant: a wait entry belongs to no task");
}
