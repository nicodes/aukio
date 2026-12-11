// Task table, tokens, join, results, cancellation, kill, shutdown and dump, on the simulation backend.
import aukio from "../..";
import platform.aukio;

var log: u8[>..] = [];

coro fn worker(name: i64, ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    aukio::sleep(ms);
    print("worker ", name, " done at ", aukio::now() / 1000000);
    return name * 10;
}

coro fn joiner(name: i64, target: u64) -> i64 yield aukio::Waits resume aukio::Event {
    let e = aukio::join_token(target);
    print("joiner ", name, " saw ", e, " at ", aukio::now() / 1000000);
    return name;
}

// A task that stops when asked and cleans up, with a wait of its own after the cancel was delivered.
coro fn polite() -> i64 yield aukio::Waits resume aukio::Event {
    var rounds = 0;
    loop {
        let e = aukio::sleep(10);
        if e == aukio::Err.Cancelled { break; }
        rounds += 1;
    }
    print("polite cancelled after ", rounds, " rounds, cancel flag ", aukio::is_cancelled());
    let again = aukio::sleep(5);
    print("polite cleanup sleep gave ", again, " at ", aukio::now() / 1000000);
    return rounds;
}

// A task that never stops by itself.
coro fn stubborn() yield aukio::Waits resume aukio::Event {
    loop { aukio::sleep(1000); }
}

coro fn spawner(depth: i64) -> i64 yield aukio::Waits resume aukio::Event {
    if depth == 0 { return 0; }
    let h = aukio::spawn(tasks, spawner { depth - 1 });
    aukio::join(tasks, h);
    return aukio::take_result(tasks.spawners, h) + 1;
}

// Kills itself from inside its own resume.
coro fn suicide(h: aukio::Handle<suicide>) yield aukio::Waits resume aukio::Event {
    aukio::sleep(1);
    print("suicide: before");
    aukio::kill(tasks, h);
    print("suicide: still running after kill");
    aukio::sleep(1);
    print("suicide: unreachable");
}

root struct Tasks {
    workers:   aukio::Cell<worker>[>..]   = [],
    joiners:   aukio::Cell<joiner>[>..]   = [],
    polites:   aukio::Cell<polite>[>..]   = [],
    stubborns: aukio::Cell<stubborn>[>..] = [],
    spawners:  aukio::Cell<spawner>[>..]  = [],
    suicides:  aukio::Cell<suicide>[>..]  = [],
}
var tasks: Tasks = Tasks { .. };

fn section(name: const u8[:]) {
    print("== ", name);
    aukio_testing::reset(tasks, 1);
}

fn main() {
    section("spawn, run, take_result");
    let a = aukio::spawn(tasks, worker { 1, 30 });
    let b = aukio::spawn(tasks, worker { 2, 10 });
    print("done before run: ", aukio::is_done(a));
    aukio::run(tasks);
    print("done after run: ", aukio::is_done(a), " ", aukio::is_done(b));
    print("results ", aukio::take_result(tasks.workers, a), " ", aukio::take_result(tasks.workers, b));
    print("slots in use ", aukio_testing::slots_in_use(), " held ", aukio_testing::held());

    section("several joiners, one target");
    let t = aukio::spawn(tasks, worker { 7, 20 });
    let tok = aukio::token_of(t);
    let j1 = aukio::spawn(tasks, joiner { 1, tok });
    let j2 = aukio::spawn(tasks, joiner { 2, tok });
    let j3 = aukio::spawn(tasks, joiner { 3, tok });
    aukio::run(tasks);
    print("joiner results ", aukio::take_result(tasks.joiners, j1), aukio::take_result(tasks.joiners, j2), aukio::take_result(tasks.joiners, j3));
    print("target result ", aukio::take_result(tasks.workers, t));

    section("join a finished task and a killed task");
    let f = aukio::spawn(tasks, worker { 4, 5 });
    aukio::run(tasks);
    let jf = aukio::spawn(tasks, joiner { 10, aukio::token_of(f) });
    let victim = aukio::spawn(tasks, worker { 5, 500 });
    let jk = aukio::spawn(tasks, joiner { 11, aukio::token_of(victim) });
    aukio::wait_until(tasks, aukio::now() + 100000000);
    print("killing the victim at ", aukio::now() / 1000000, ", held ", aukio_testing::held());
    aukio::kill(tasks, victim);
    print("held after kill ", aukio_testing::held());
    aukio::run(tasks);
    print("joiners ", aukio::take_result(tasks.joiners, jf), " ", aukio::take_result(tasks.joiners, jk));
    aukio::detach(tasks, f);
    print("slots in use ", aukio_testing::slots_in_use(), " held ", aukio_testing::held());

    section("a spawned task spawns tasks");
    let s = aukio::spawn(tasks, spawner { 4 });
    aukio::run(tasks);
    print("spawner depth result ", aukio::take_result(tasks.spawners, s));

    section("cancel with cleanup, and a grace kill");
    let p = aukio::spawn(tasks, polite {});
    let st = aukio::spawn(tasks, stubborn {});
    aukio::wait_until(tasks, aukio::now() + 35000000);
    aukio::cancel(tasks, p, 0);
    aukio::cancel(tasks, st, 50);
    aukio::run(tasks);
    print("polite result ", aukio::take_result(tasks.polites, p), " finished at ", aukio::now() / 1000000);
    print("stubborn was killed after its grace, held ", aukio_testing::held(), " slots ", aukio_testing::slots_in_use());

    section("kill from inside a task");
    let id = aukio::spawn(tasks, suicide { aukio::Handle<suicide> { 0, 1 } });
    aukio::detach(tasks, id);
    aukio::run(tasks);
    print("live ", aukio_testing::live(), " held ", aukio_testing::held());

    section("shutdown");
    aukio::spawn_detached(tasks, polite {});
    aukio::spawn_detached(tasks, stubborn {});
    aukio::spawn_detached(tasks, stubborn {});
    aukio::wait_until(tasks, aukio::now() + 1000000);
    aukio::dump(tasks);
    aukio::shutdown(tasks, 100);
    print("after shutdown live ", aukio_testing::live(), " held ", aukio_testing::held(), " at ", aukio::now() / 1000000);

    section("slots are reused first in, first out");
    let h1 = aukio::spawn(tasks, worker { 1, 1 });
    let h2 = aukio::spawn(tasks, worker { 2, 1 });
    let h3 = aukio::spawn(tasks, worker { 3, 1 });
    aukio::run(tasks);
    aukio::take_result(tasks.workers, h2);
    aukio::take_result(tasks.workers, h1);
    aukio::take_result(tasks.workers, h3);
    let n1 = aukio::spawn(tasks, worker { 4, 1 });
    let n2 = aukio::spawn(tasks, worker { 5, 1 });
    let n3 = aukio::spawn(tasks, worker { 6, 1 });
    print("reused slots ", n1.index, n2.index, n3.index, " cells ", tasks.workers.len);
    aukio::run(tasks);
    aukio::detach(tasks, n1);
    aukio::detach(tasks, n2);
    aukio::detach(tasks, n3);

    section("cells and generations");
    let x = aukio::spawn(tasks, worker { 1, 1 });
    aukio::run(tasks);
    aukio::take_result(tasks.workers, x);
    let y = aukio::spawn(tasks, worker { 2, 1 });
    print("slot reused ", x.index == y.index, " generation grew ", y.generation > x.generation, " cells ", tasks.workers.len);
    aukio::run(tasks);
    aukio::take_result(tasks.workers, y);
}
