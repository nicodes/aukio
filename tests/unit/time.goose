// The timer wheel, sleeps and intervals on the virtual clock: exact wake times across every level, the 2^36 ms
// boundary, removal, cascading, and the tick helpers.
import aukio from "../..";
import platform.aukio;

coro fn sleeper(label: i64, ns: i64) yield aukio::Waits resume aukio::Event {
    aukio::sleep_ns(ns);
    print("sleeper ", label, " woke at ", aukio::now(), " wanted ", ns);
}

var crowd_fired:   i64  = 0;
var crowd_last:    i64  = 0;
var crowd_ordered: bool = true;

// Many timers armed inside one millisecond tick: they fire in deadline order within the tick whatever order they were set in.
coro fn crowd_sleeper(ns: i64) yield aukio::Waits resume aukio::Event {
    aukio::sleep_ns(ns);
    crowd_fired += 1;
    if aukio::now() < crowd_last { crowd_ordered = false; }
    crowd_last = aukio::now();
}

coro fn ticker(count: i64, period: i64, policy: aukio::Missed, work_ns: i64) yield aukio::Waits resume aukio::Event {
    var next = aukio::now() + period;
    for i in count {
        next = aukio::tick(next, period, policy);
        print("tick ", i, " at ", aukio::now() / 1000000, " ms, next ", next / 1000000);
        if work_ns > 0 { aukio::sleep_ns(work_ns); }
    }
}

coro fn marker(label: i64) yield aukio::Waits resume aukio::Event {
    aukio::sleep(1);
    print("marker ", label);
}

// Stands in for an input task: after `ns` it tells the host loop.
coro fn hearer(ns: i64) yield aukio::Waits resume aukio::Event {
    aukio::sleep_ns(ns);
    aukio::wake_host();
    print("hearer woke the host at ", aukio::now());
}

root struct Tasks {
    hearers:  aukio::Cell<hearer>[>..]        = [],
    sleepers: aukio::Cell<sleeper>[>..]       = [],
    tickers:  aukio::Cell<ticker>[>..]        = [],
    crowd:    aukio::Cell<crowd_sleeper>[>..] = [],
    markers:  aukio::Cell<marker>[>..]        = [],
}
var tasks: Tasks = Tasks { .. };

fn section(name: const u8[:]) {
    print("== ", name);
    aukio_testing::reset(tasks, 1);
}

fn main() {
    section("wake times are exact on every level");
    // Sub-millisecond, level 0 edges, and one deadline per level boundary.
    let deadlines: i64[14] = [1, 999999, 1000000, 1500000, 63000000, 64000000, 65000000, 4095000000, 4096000000,
                              262143000000, 262144000000, 16777216000000, 1073741824000000, 68719476735000000];
    for i in 14 { aukio::spawn_detached(tasks, sleeper { i, deadlines[i] }); }
    aukio::run(tasks);
    print("wheel empty ", aukio::next_deadline() == aukio::NO_DEADLINE, " held ", aukio_testing::held());

    section("2^36 ms and beyond");
    aukio::spawn_detached(tasks, sleeper { 0, 68719476736000000 });
    aukio::spawn_detached(tasks, sleeper { 1, 68719476737000000 });
    aukio::spawn_detached(tasks, sleeper { 2, 200000000000000000 });
    aukio::spawn_detached(tasks, sleeper { 3, 5000000 });
    aukio::run(tasks);
    print("wheel empty ", aukio::next_deadline() == aukio::NO_DEADLINE, " held ", aukio_testing::held());

    section("the earliest deadline is exact and removal updates it");
    let h1 = aukio::spawn(tasks, sleeper { 1, 3000000000 });
    let h2 = aukio::spawn(tasks, sleeper { 2, 7777777 });
    let h3 = aukio::spawn(tasks, sleeper { 3, 70000000000 });
    aukio::poll(tasks);
    print("next deadline ", aukio::next_deadline());
    aukio::kill(tasks, h2);
    print("after killing the earliest ", aukio::next_deadline());
    aukio::kill(tasks, h1);
    print("after killing the next ", aukio::next_deadline());
    aukio::kill(tasks, h3);
    print("after killing the last ", aukio::next_deadline() == aukio::NO_DEADLINE, " held ", aukio_testing::held());

    section("a crowd of timers in one tick fires completely, and the earliest stays exact through removals");
    // 5000 sleepers inside the tick that starts at 50 ms, set in a scrambled order.
    var handles: aukio::Handle<crowd_sleeper>[..5000] = [];
    for i in 5000 { handles.push(aukio::spawn(tasks, crowd_sleeper { 50000000 + ((i * 7919) % 5000) * 100 })); }
    aukio::poll(tasks);
    print("crowd next deadline ", aukio::next_deadline());
    for i in 5000 {
        if (i * 7919) % 5000 == 0 || (i * 7919) % 5000 == 1 || (i * 7919) % 5000 == 4999 { aukio::kill(tasks, handles[i]); }
    }
    print("after killing the first two and the last ", aukio::next_deadline());
    aukio::run(tasks);
    print("crowd fired ", crowd_fired, " in order ", crowd_ordered, " held ", aukio_testing::held());

    section("timers at the same instant fire in the order they were set");
    for i in 6 { aukio::spawn_detached(tasks, sleeper { i, 10000000 }); }
    aukio::run(tasks);

    section("cascading while the clock is advanced by hand");
    aukio::spawn_detached(tasks, sleeper { 1, 100000000 });
    aukio::spawn_detached(tasks, sleeper { 2, 5000000000 });
    aukio::poll(tasks);
    aukio_testing::advance(99999999);
    print("after 99.999999 ms: live ", aukio_testing::live(), " held ", aukio_testing::held());
    aukio::poll(tasks);
    aukio_testing::advance(1);
    aukio::poll(tasks);
    aukio_testing::advance(4900000000);
    aukio::run(tasks);

    section("intervals: burst, delay and skip");
    // Each tick of work takes 25 ms against a 10 ms period, so ticks are missed.
    aukio::spawn_detached(tasks, ticker { 4, 10000000, aukio::Missed.Burst, 25000000 });
    aukio::run(tasks);
    aukio::spawn_detached(tasks, ticker { 4, 10000000, aukio::Missed.Delay, 25000000 });
    aukio::run(tasks);
    aukio::spawn_detached(tasks, ticker { 4, 10000000, aukio::Missed.Skip, 25000000 });
    aukio::run(tasks);
    print("next_tick ", aukio::next_tick(100, 10, 135, aukio::Missed.Burst), " ", aukio::next_tick(100, 10, 135, aukio::Missed.Delay), " ", aukio::next_tick(100, 10, 135, aukio::Missed.Skip), " ", aukio::next_tick(100, 10, 105, aukio::Missed.Skip));

    section("wait_until spends the time to its deadline on the virtual clock");
    aukio::spawn_detached(tasks, marker { 1 });
    let live = aukio::wait_until(tasks, aukio::now() + 500000).live;
    print("after 0.5 ms: live ", live, " now ", aukio::now());
    let live2 = aukio::wait_until(tasks, aukio::now() + 600000).live;
    print("after 1.1 ms: live ", live2, " now ", aukio::now());
    print("past deadline ", aukio::wait_until(tasks, aukio::now() - 5).live, " now ", aukio::now());

    section("wait_until: an absolute deadline, an early wake_host, and poll that never waits");
    aukio::spawn_detached(tasks, sleeper { 9, 5000000 });
    let first = aukio::wait_until(tasks, 2000000);
    print("deadline 2 ms: now ", aukio::now(), " deadline ", first.deadline, " host ", first.host, " live ", first.live);
    aukio::spawn_detached(tasks, hearer { 1000000 });
    let early = aukio::wait_until(tasks, 4000000);
    print("early wake: now ", aukio::now(), " deadline ", early.deadline, " host ", early.host, " live ", early.live);
    let again = aukio::wait_until(tasks, 4500000);
    print("then the deadline: now ", aukio::now(), " deadline ", again.deadline, " host ", again.host);
    let before = aukio::now();
    let live3 = aukio::poll(tasks);
    print("poll does not wait: moved ", aukio::now() - before, " live ", live3);
    aukio::run(tasks);
}
