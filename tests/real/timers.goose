// The operating-system backend's clock and timers: sleeps, timeouts, ticks, cancels and `poll_once` take real time,
// never fire early, and wake in deadline order. The bounds are loose on the late side (a loaded runner may be slow)
// and strict on the early side (a timer must never fire before its deadline).
import aukio from "../..";
import platform.aukio;

let MS: i64 = 1000000;
// How late a wake may be before the test fails: far above jitter, far below a missed timer.
let LATE: i64 = 200000000;

coro fn sleeper(ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    let t0 = aukio::now();
    aukio_sleep(ms);
    return aukio::now() - t0;
}

coro fn ordered(label: i64, ms: i64) yield aukio::Waits resume aukio::Event {
    aukio_sleep(ms);
    print("woke ", label);
}

coro fn ticker(count: i64) -> i64 yield aukio::Waits resume aukio::Event {
    let t0 = aukio::now();
    var next = t0 + 20 * MS;
    for i in count { next = aukio_tick(next, 20 * MS, aukio::Missed.Skip); }
    return aukio::now() - t0;
}

coro fn timed_out(ms: i64, child_ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    let t0 = aukio::now();
    let r = aukio_timeout(ms, sleeper { child_ms });
    if r.finished { return 0 - 1; }
    return aukio::now() - t0;
}

root struct Tasks {
    sleepers: aukio::Cell<sleeper>[>..]   = [],
    ordered:  aukio::Cell<ordered>[>..]   = [],
    tickers:  aukio::Cell<ticker>[>..]    = [],
    timeouts: aukio::Cell<timed_out>[>..] = [],
}
var tasks: Tasks = Tasks { .. };

fn within(name: const u8[:], took: i64, want: i64) {
    if took < want || took > want + LATE {
        print("FAIL ", name, ": took ", took, " ns, wanted ", want, " to ", want + LATE);
        assert(false);
    }
    print("ok ", name);
}

fn main() {
    let a = aukio::spawn(tasks, sleeper { 30 });
    aukio::run(tasks);
    within("a sleep lasts its time", aukio::take_result(tasks.sleepers, a), 30 * MS);

    aukio::spawn_detached(tasks, ordered { 3, 45 });
    aukio::spawn_detached(tasks, ordered { 1, 15 });
    aukio::spawn_detached(tasks, ordered { 2, 30 });
    aukio::run(tasks);
    print("ok timers wake in deadline order");

    let t = aukio::spawn(tasks, ticker { 4 });
    aukio::run(tasks);
    within("four ticks of 20 ms", aukio::take_result(tasks.tickers, t), 80 * MS);

    let o = aukio::spawn(tasks, timed_out { 25, 5000 });
    aukio::run(tasks);
    within("a timeout stops its child at the deadline", aukio::take_result(tasks.timeouts, o), 25 * MS);

    // A cancelled sleeper wakes at once, not at its deadline.
    let s = aukio::spawn(tasks, sleeper { 5000 });
    aukio::poll_once(tasks, 5 * MS);
    let t0 = aukio::now();
    aukio::cancel(tasks, s, 0);
    aukio::run(tasks);
    within("a cancel wakes a sleeper at once", aukio::now() - t0, 0);
    aukio::take_result(tasks.sleepers, s);

    // poll_once spends its budget when nothing else happens, and runs due timers inside it.
    aukio::spawn_detached(tasks, ordered { 9, 10 });
    let p0 = aukio::now();
    let alive = aukio::poll_once(tasks, 40 * MS);
    within("poll_once spends its budget", aukio::now() - p0, 40 * MS);
    print("ok poll_once ran the due timer, ", alive, " tasks left");

    // A zero budget polls without waiting.
    aukio::spawn_detached(tasks, ordered { 10, 1000 });
    let z0 = aukio::now();
    aukio::poll_once(tasks, 0);
    within("a zero budget does not wait", aukio::now() - z0, 0);
}
