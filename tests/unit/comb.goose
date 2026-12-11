// Combinators: timeout, select2/3 and join2/3, nested, cancelled, and what a dropped loser leaves behind.
import aukio from "../..";
import platform.aukio;

coro fn nap(label: i64, ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    let e = aukio::sleep(ms);
    if e != aukio::Err.Ok { return -label; }
    return label;
}

coro fn instant(label: i64) -> i64 yield aukio::Waits resume aukio::Event {
    if false { let e = yield aukio::Waits {}; }
    return label;
}

coro fn with_timeout(ms: i64, nap_ms: i64) -> bool yield aukio::Waits resume aukio::Event {
    let t = aukio::timeout(ms, nap { 1, nap_ms });
    print("timeout ", ms, " over nap ", nap_ms, ": finished ", t.finished, " at ", aukio::now() / 1000000);
    if t.finished { print("  child result ", result(t.child)); }
    return t.finished;
}

coro fn selecting() yield aukio::Waits resume aukio::Event {
    let s = aukio::select2(nap { 1, 30 }, nap { 2, 10 });
    print("select2 winner ", s.which, " at ", aukio::now() / 1000000, " result ", result(s.b));
    let s3 = aukio::select3(nap { 1, 50 }, nap { 2, 40 }, nap { 3, 45 });
    print("select3 winner ", s3.which, " at ", aukio::now() / 1000000, " result ", result(s3.b));
    let first = aukio::select2(instant { 9 }, nap { 2, 10 });
    print("select2 with an instant child: winner ", first.which, " at ", aukio::now() / 1000000);
    let second = aukio::select2(nap { 2, 10 }, instant { 8 });
    print("select2 with an instant second child: winner ", second.which, " at ", aukio::now() / 1000000);
    print("held while select is running ", aukio_testing::held());
}

coro fn joining() yield aukio::Waits resume aukio::Event {
    let j = aukio::join2(nap { 1, 20 }, nap { 2, 35 });
    print("join2 at ", aukio::now() / 1000000, " results ", result(j.a), " ", result(j.b));
    let j3 = aukio::join3(nap { 1, 5 }, instant { 2 }, nap { 3, 15 });
    print("join3 at ", aukio::now() / 1000000, " results ", result(j3.a), " ", result(j3.b), " ", result(j3.c));
}

coro fn nesting() yield aukio::Waits resume aukio::Event {
    let t = aukio::timeout(50, aukio::select2 { nap { 1, 70 }, nap { 2, 90 } });
    print("timeout over select2: finished ", t.finished, " at ", aukio::now() / 1000000);
    let u = aukio::timeout(100, aukio::select2 { nap { 1, 70 }, nap { 2, 30 } });
    print("timeout over select2: finished ", u.finished, " winner ", result(u.child).which, " at ", aukio::now() / 1000000);
    let v = aukio::timeout(40, aukio::timeout { 100, nap { 1, 60 } });
    print("timeout over timeout: finished ", v.finished, " at ", aukio::now() / 1000000);
    let w = aukio::join2(aukio::select2 { nap { 1, 10 }, nap { 2, 20 } }, aukio::timeout { 15, nap { 3, 50 } });
    print("join2 of combinators at ", aukio::now() / 1000000, " select ", result(w.a).which, " timeout finished ", result(w.b).finished);
}

// Cancelled while inside combinators: every child leaf sees the cancel.
coro fn cancelled_select() -> i64 yield aukio::Waits resume aukio::Event {
    let s = aukio::select2(nap { 1, 1000 }, nap { 2, 2000 });
    print("cancelled select2: winner ", s.which, " result ", if s.which == 0 { result(s.a) } else { result(s.b) }, " at ", aukio::now() / 1000000);
    let t = aukio::timeout(5000, nap { 3, 4000 });
    print("later timeout finished ", t.finished, " result ", result(t.child), " at ", aukio::now() / 1000000);
    return 1;
}

coro fn many_children() yield aukio::Waits resume aukio::Event {
    // Four children of two interests each would need more than eight; two of them nest properly.
    let a = aukio::select2(nap { 1, 10 }, nap { 2, 20 });
    print("small select ok, winner ", a.which);
}

root struct Tasks {
    timeouts: aukio::Cell<with_timeout>[>..]     = [],
    selects:  aukio::Cell<selecting>[>..]        = [],
    joins:    aukio::Cell<joining>[>..]          = [],
    nests:    aukio::Cell<nesting>[>..]          = [],
    cancels:  aukio::Cell<cancelled_select>[>..] = [],
    manys:    aukio::Cell<many_children>[>..]    = [],
}
var tasks: Tasks = Tasks { .. };

fn section(name: const u8[:]) {
    print("== ", name);
    aukio_testing::reset(tasks, 1);
}

fn main() {
    section("timeout");
    aukio::spawn_detached(tasks, with_timeout { 100, 30 });
    aukio::spawn_detached(tasks, with_timeout { 100, 500 });
    aukio::run(tasks);
    print("held ", aukio_testing::held(), " live ", aukio_testing::live());

    section("select");
    aukio::spawn_detached(tasks, selecting {});
    aukio::run(tasks);
    print("held ", aukio_testing::held(), " live ", aukio_testing::live());

    section("join");
    aukio::spawn_detached(tasks, joining {});
    aukio::run(tasks);
    print("held ", aukio_testing::held(), " live ", aukio_testing::live());

    section("nested");
    aukio::spawn_detached(tasks, nesting {});
    aukio::run(tasks);
    print("held ", aukio_testing::held(), " live ", aukio_testing::live());

    section("cancel inside combinators");
    let c = aukio::spawn(tasks, cancelled_select {});
    aukio::wait_until(tasks, aukio::now() + 100000000);
    aukio::cancel(tasks, c, 0);
    aukio::run(tasks);
    print("result ", aukio::take_result(tasks.cancels, c), " held ", aukio_testing::held());

    section("one more select");
    aukio::spawn_detached(tasks, many_children {});
    aukio::run(tasks);
}
