// tasks.goose: the benchmark task kinds.
import os;

var n_total:   i64 = 0;
var spread_ms: i64 = 1;
var armed:     i64 = 0;
var fired:     i64 = 0;
var last_fire: i64 = 0;

coro fn child(x: i64) -> i64 yield aukio::Waits resume aukio::Event {
    if false { aukio::yield_now(); }
    return x + 1;
}

// The batch's handles live in a global: a handle array inside the coroutine's frame was copied whole (8 KB) on every
// push and every join argument, which made this benchmark measure memcpy.
var handles: aukio::Handle<child>[..1000] = [];

coro fn bench_spawn() yield aukio::Waits resume aukio::Event {
    let batch: i64 = 1000;
    var sum: i64 = 0;
    let started = clock_ns();
    var done: i64 = 0;
    while done < n_total {
        for i in batch { handles.push(aukio::spawn(tasks, child { i })); }
        for i in batch {
            aukio::join(tasks, handles[i]);
            sum += aukio::take_result(tasks.children, handles[i]);
        }
        handles.clear();
        done += batch;
    }
    let took = clock_ns() - started;
    print("spawn ", done, " ", took / done, " ns/op (sum ", sum, ")");
}

coro fn bench_spawn_seq() yield aukio::Waits resume aukio::Event {
    var sum: i64 = 0;
    let started = clock_ns();
    for i in n_total {
        let h = aukio::spawn(tasks, child { i });
        aukio::join(tasks, h);
        sum += aukio::take_result(tasks.children, h);
    }
    let took = clock_ns() - started;
    print("spawn_seq ", n_total, " ", took / n_total, " ns/op (sum ", sum, ")");
}

coro fn sleeper(deadline: i64) yield aukio::Waits resume aukio::Event {
    armed += 1;
    aukio::sleep_until(deadline);
    fired += 1;
    last_fire = clock_ns();
}

// Arms n sleepers on deadlines spread evenly over `spread_ms` milliseconds (default 1), then waits for all to fire.
coro fn bench_timers() yield aukio::Waits resume aukio::Event {
    let started = clock_ns();
    let lead = 3000000000 + n_total * 3000;
    last_fire = 0;
    let base = aukio::now() + lead;
    let os_base = clock_ns() + lead;
    for i in n_total { aukio::spawn_detached(tasks, sleeper { base + ((i * 7919) % n_total) * (spread_ms * 1000000 / n_total) }); }
    while armed < n_total { aukio::yield_now(); }
    let armed_at = clock_ns();
    while fired < n_total { aukio::sleep(100); }
    print("timers ", n_total, " arm ", (armed_at - started) / n_total, " ns/op, fire ", (last_fire - os_base) / n_total, " ns/op");
}

var chan = aukio::channel<i64>(64);

coro fn chan_producer() yield aukio::Waits resume aukio::Event {
    for i in n_total { aukio::send(chan, i); }
    aukio::close_channel(chan);
}

coro fn chan_consumer() -> i64 yield aukio::Waits resume aukio::Event {
    var sum: i64 = 0;
    let started = clock_ns();
    loop {
        let r = aukio::recv<i64>(chan);
        guard r.ok else { break; }
        sum += r.value;
    }
    let took = clock_ns() - started;
    print("channel ", n_total, " ", took / n_total, " ns/msg (sum ", sum, ")");
    return sum;
}

coro fn bench_channel() yield aukio::Waits resume aukio::Event {
    aukio::spawn_detached(tasks, chan_producer {});
    aukio::spawn_detached(tasks, chan_consumer {});
}

var ping_a = aukio::Notify {};
var ping_b = aukio::Notify {};

coro fn ping_side_a() yield aukio::Waits resume aukio::Event {
    let started = clock_ns();
    for i in n_total {
        aukio::notify_one(ping_b);
        aukio::notified(ping_a);
    }
    let took = clock_ns() - started;
    print("pingpong ", n_total, " ", took / n_total, " ns/round trip");
}

coro fn ping_side_b() yield aukio::Waits resume aukio::Event {
    for i in n_total {
        aukio::notified(ping_b);
        aukio::notify_one(ping_a);
    }
}

coro fn bench_pingpong() yield aukio::Waits resume aukio::Event {
    aukio::spawn_detached(tasks, ping_side_b {});
    aukio::spawn_detached(tasks, ping_side_a {});
}

coro fn idler() yield aukio::Waits resume aukio::Event {
    armed += 1;
    aukio::sleep(3600000);
}

coro fn bench_idle() yield aukio::Waits resume aukio::Event {
    for i in n_total { aukio::spawn_detached(tasks, idler {}); }
    while armed < n_total { aukio::yield_now(); }
    print("idle ", n_total, " ready");
    aukio::sleep(4000);
}

root struct Tasks {
    children:      aukio::Cell<child>[>..]           = [],
    spawners:      aukio::Cell<bench_spawn>[>..]     = [],
    seqs:          aukio::Cell<bench_spawn_seq>[>..] = [],
    sleepers:      aukio::Cell<sleeper>[>..]         = [],
    timer_benches: aukio::Cell<bench_timers>[>..]    = [],
    producers:     aukio::Cell<chan_producer>[>..]   = [],
    consumers:     aukio::Cell<chan_consumer>[>..]   = [],
    chan_benches:  aukio::Cell<bench_channel>[>..]   = [],
    pa:            aukio::Cell<ping_side_a>[>..]     = [],
    pb:            aukio::Cell<ping_side_b>[>..]     = [],
    pp_benches:    aukio::Cell<bench_pingpong>[>..]  = [],
    idlers:        aukio::Cell<idler>[>..]           = [],
    idle_benches:  aukio::Cell<bench_idle>[>..]      = [],
}
var tasks: Tasks = Tasks { .. };
