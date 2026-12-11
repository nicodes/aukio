// The operating-system backend's clock and timers: sleeps, timeouts, ticks, cancels and `wait_until` take real time,
// never fire early, and wake in deadline order. The bounds are loose on the late side (a loaded runner may be slow)
// and strict on the early side (a timer must never fire before its deadline).
import aukio from "../..";
import platform.aukio;

let MS: i64 = 1000000;
// How late a wake may be before the test fails: far above jitter, far below a missed timer.
let LATE: i64 = 200000000;

coro fn sleeper(ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    let t0 = aukio::now();
    aukio::sleep(ms);
    return aukio::now() - t0;
}

coro fn ordered(label: i64, ms: i64) yield aukio::Waits resume aukio::Event {
    aukio::sleep(ms);
    print("woke ", label);
}

// Stands in for an input task: it hears something after `ms` and tells the host loop.
coro fn hears(ms: i64) yield aukio::Waits resume aukio::Event {
    aukio::sleep(ms);
    aukio::wake_host();
}

coro fn ticker(count: i64) -> i64 yield aukio::Waits resume aukio::Event {
    let t0 = aukio::now();
    var next = t0 + 20 * MS;
    for i in count { next = aukio::tick(next, 20 * MS, aukio::Missed.Skip); }
    return aukio::now() - t0;
}

coro fn timed_out(ms: i64, child_ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    let t0 = aukio::now();
    let r = aukio::timeout(ms, sleeper { child_ms });
    if r.finished { return 0 - 1; }
    return aukio::now() - t0;
}

root struct Tasks {
    sleepers: aukio::Cell<sleeper>[>..]   = [],
    ordered:  aukio::Cell<ordered>[>..]   = [],
    tickers:  aukio::Cell<ticker>[>..]    = [],
    timeouts: aukio::Cell<timed_out>[>..] = [],
    hears:    aukio::Cell<hears>[>..]     = [],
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
    aukio::wait_until(tasks, aukio::now() + 5 * MS);
    let t0 = aukio::now();
    aukio::cancel(tasks, s, 0);
    aukio::run(tasks);
    within("a cancel wakes a sleeper at once", aukio::now() - t0, 0);
    aukio::take_result(tasks.sleepers, s);

    // wait_until spends the time to its deadline when nothing else happens, and runs due timers inside it.
    aukio::spawn_detached(tasks, ordered { 9, 10 });
    let p0 = aukio::now();
    let alive = aukio::wait_until(tasks, aukio::now() + 40 * MS).live;
    within("wait_until spends the time to its deadline", aukio::now() - p0, 40 * MS);
    print("ok wait_until ran the due timer, ", alive, " tasks left");

    // wait_until returns early when a task calls wake_host, long before its deadline.
    let idle = aukio::spawn(tasks, sleeper { 5000 });
    aukio::spawn_detached(tasks, hears { 10 });
    let h0 = aukio::now();
    let woke = aukio::wait_until(tasks, h0 + 2000 * MS);
    within("wait_until wakes early for wake_host", aukio::now() - h0, 10 * MS);
    assert(woke.host && !woke.deadline && woke.live == 1);
    // And it honours the deadline when nothing wakes it: the deadline is absolute.
    let d0 = aukio::now();
    let held = aukio::wait_until(tasks, d0 + 25 * MS);
    within("wait_until honours an absolute deadline", aukio::now() - d0, 25 * MS);
    assert(held.deadline && !held.host);
    aukio::kill(tasks, idle);

    // poll never waits.
    aukio::spawn_detached(tasks, ordered { 10, 1000 });
    let z0 = aukio::now();
    aukio::poll(tasks);
    within("poll does not wait", aukio::now() - z0, 0);

    // Timer slack: sleepers whose deadlines fall in one window wake together, none earlier than its deadline.
    // The window is a multiple of the slack on the runtime clock, so start just after a boundary.
    let window = 100 * MS;
    let boundary = (aukio::now() / window + 1) * window;
    aukio::spawn_detached(tasks, sleeper { 0 });
    aukio::wait_until(tasks, boundary + 2 * MS);
    aukio::set_timer_slack(window);
    let c1 = aukio::spawn(tasks, sleeper { 5 });
    let c2 = aukio::spawn(tasks, sleeper { 12 });
    let c3 = aukio::spawn(tasks, sleeper { 19 });
    aukio::wait_until(tasks, aukio::now() + 2 * window);
    let w1 = aukio::take_result(tasks.sleepers, c1);
    let w2 = aukio::take_result(tasks.sleepers, c2);
    let w3 = aukio::take_result(tasks.sleepers, c3);
    within("a slackened sleep is not early", w1, 5 * MS);
    within("a slackened sleep is not early (second)", w2, 12 * MS);
    within("a slackened sleep is not early (third)", w3, 19 * MS);
    // One wait woke them all, so the three sleeps (started together) end within two milliseconds of each other.
    assert(w2 - w1 < 2 * MS && w1 - w2 < 2 * MS && w3 - w1 < 2 * MS && w1 - w3 < 2 * MS);
    print("ok sleepers in one slack window wake together");
    aukio::set_timer_slack(0);
}
