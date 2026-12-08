// The wake protocol: the single-wake rule, eager removal, run-queue fairness and the per-resume operation budget.
import aukio from "../..";
import platform.aukio;

struct Item { id: i64 }
var chan = aukio::channel<Item>(1024);
var note = aukio::Notify {};
var counts: i64[4]  = [0; 4];
var order:  u8[>..] = [];

coro fn waiter(ms: i64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    let e = aukio_sleep(ms);
    counts[0] += 1;
    return e;
}

// Waits on a timer and on the channel at once.
coro fn selector(ms: i64) yield aukio::Waits resume aukio::Event {
    let s = aukio_select2(aukio_sleep { ms }, aukio_recv<Item> { chan });
    counts[1] += 1;
    print("selector woke: winner ", s.which, " at ", aukio::now() / 1000000);
}

// Two tasks that wake each other every turn, and a third that must still run every turn.
coro fn ping(name: i64, rounds: i64) yield aukio::Waits resume aukio::Event {
    for i in rounds {
        counts[0] += 1;
        aukio::notify_one(note);
        aukio_notified(note);
    }
}

coro fn spinner() yield aukio::Waits resume aukio::Event {
    loop {
        counts[2] += 1;
        aukio_yield_now();
    }
}

// Receives `n` values that are already there: only the budget keeps it from running forever in one resume.
coro fn drain(n: i64) -> i64 yield aukio::Waits resume aukio::Event {
    var got = 0;
    for i in n {
        let r = aukio_recv<Item>(chan);
        got += r.value.id;
    }
    counts[3] = counts[2];
    return got;
}

coro fn mark(c: u8, again: i64) yield aukio::Waits resume aukio::Event {
    for i in again {
        order.push(c);
        aukio_yield_now();
    }
}

// Wakes the notified task while it runs, and records the order it ran in.
coro fn waker() yield aukio::Waits resume aukio::Event {
    order.push('w');
    aukio::notify_one(note);
    order.push('W');
}

coro fn sleeper_mark(c: u8) yield aukio::Waits resume aukio::Event {
    aukio_notified(note);
    order.push(c);
}

root struct Tasks {
    waiters:       aukio::Cell<waiter>[>..]       = [],
    selectors:     aukio::Cell<selector>[>..]     = [],
    pings:         aukio::Cell<ping>[>..]         = [],
    spinners:      aukio::Cell<spinner>[>..]      = [],
    drains:        aukio::Cell<drain>[>..]        = [],
    marks:         aukio::Cell<mark>[>..]         = [],
    wakers:        aukio::Cell<waker>[>..]        = [],
    sleeper_marks: aukio::Cell<sleeper_mark>[>..] = [],
}
var tasks: Tasks = Tasks { .. };

fn section(name: const u8[:]) {
    print("== ", name);
    aukio_testing::reset(tasks, 1);
    chan.head = 0;
    chan.len = 0;
    chan.closed = false;
    chan.receivers = 0;
    chan.senders = 0;
    note = aukio::Notify {};
    for i in 4 { counts[i] = 0; }
    order.clear();
}

fn main() {
    section("a second wake in the same turn is dropped");
    let w = aukio::spawn(tasks, waiter { 50 });
    aukio::poll_once(tasks, 0);
    let token = aukio::token_of(w);
    print("held while waiting ", aukio_testing::held());
    print("first wake ", aukio::detail_wake(token, aukio::Event.Timeout, -1), ", held now ", aukio_testing::held());
    print("second wake ", aukio::detail_wake(token, aukio::Event.Cancel, -1));
    aukio::run(tasks);
    print("resumed once: ", counts[0] == 1, ", result ", aukio::take_result(tasks.waiters, w), ", clock ", aukio::now());

    section("a task woken by the first of two interests leaves nothing behind");
    aukio::spawn_detached(tasks, selector { 100 });
    aukio::poll_once(tasks, 10000000);
    print("held while selecting ", aukio_testing::held());
    aukio::try_send(chan, Item { 1 });
    print("held after the channel won ", aukio_testing::held());
    aukio::run(tasks);
    print("selector resumed ", counts[1], " time(s), now ", aukio::now() / 1000000);

    section("a wake from inside a resume runs on the next turn");
    let s = aukio::spawn(tasks, sleeper_mark { 's' });
    aukio::poll_once(tasks, 0);
    aukio::spawn_detached(tasks, mark { 'a', 2 });
    aukio::spawn_detached(tasks, waker {});
    aukio::spawn_detached(tasks, mark { 'b', 2 });
    aukio::run(tasks);
    print("order ", order[..]);
    aukio::detach(tasks, s);

    section("two tasks that wake each other cannot starve a third");
    aukio::spawn_detached(tasks, ping { 1, 40 });
    aukio::spawn_detached(tasks, ping { 2, 40 });
    aukio::spawn_detached(tasks, spinner {});
    let live = aukio::poll_once(tasks, 0);
    print("after one poll_once: pings ", counts[0], ", spinner ", counts[2], ", live ", live);
    aukio::shutdown(tasks, 10);

    section("a task that never waits yields every 128 operations");
    aukio::spawn_detached(tasks, spinner {});
    let d = aukio::spawn(tasks, drain { 500 });
    for i in 500 { aukio::try_send(chan, Item { 1 }); }
    aukio::poll_once(tasks, 0);
    aukio::poll_once(tasks, 0);
    print("drain done ", aukio::is_done(d), ", the spinner ran ", counts[3], " times while 500 values were received");
    aukio::shutdown(tasks, 10);

    section("the budget is configurable");
    aukio::set_budget(10);
    for i in 100 { aukio::try_send(chan, Item { 1 }); }
    aukio::spawn_detached(tasks, spinner {});
    let d2 = aukio::spawn(tasks, drain { 100 });
    var polls = 0;
    while !aukio::is_done(d2) {
        aukio::poll_once(tasks, 0);
        polls += 1;
        if polls > 100 { break; }
    }
    print("drain done ", aukio::is_done(d2), ", the spinner ran ", counts[3], " times while 100 values were received with a budget of 10");
    aukio::set_budget(128);
    aukio::shutdown(tasks, 10);
    print("held ", aukio_testing::held());
}
