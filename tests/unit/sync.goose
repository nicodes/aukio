// Channels, oneshots and notify: FIFO order, closing, permits, and wake-one forwarding when a woken waiter is
// killed or cancelled before it runs.
import aukio from "../..";
import platform.aukio;

struct Item { id: i64, from: i64 }

var chan = aukio::channel<Item>(3);
var once = aukio::Oneshot<i64> { .. };
var note = aukio::Notify {};

coro fn producer(from: i64, count: i64) yield aukio::Waits resume aukio::Event {
    for i in count {
        let ok = aukio_send(chan, Item { i, from });
        if !ok { print("producer ", from, " stopped at ", i); return; }
    }
    print("producer ", from, " sent ", count, " at ", aukio::now() / 1000000);
}

coro fn consumer(label: i64, pause_ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    var got = 0;
    loop {
        let r = aukio_recv<Item>(chan);
        guard r.ok else { break; }
        print("consumer ", label, " got ", r.value.from, ":", r.value.id, " at ", aukio::now() / 1000000);
        got += 1;
        if pause_ms > 0 { aukio_sleep(pause_ms); }
    }
    print("consumer ", label, " saw close after ", got);
    return got;
}

coro fn one_recv(label: i64) yield aukio::Waits resume aukio::Event {
    let r = aukio_recv_once<i64>(once);
    print("oneshot receiver ", label, " ok ", r.ok, " value ", r.value);
}

coro fn notified(label: i64) -> i64 yield aukio::Waits resume aukio::Event {
    let e = aukio_notified(note);
    print("notified ", label, " ", e, " at ", aukio::now() / 1000000);
    return label;
}

coro fn closer(ms: i64) yield aukio::Waits resume aukio::Event {
    aukio_sleep(ms);
    aukio::close_channel(chan);
    print("channel closed at ", aukio::now() / 1000000);
}

root struct Tasks {
    producers: aukio::Cell<producer>[>..] = [],
    consumers: aukio::Cell<consumer>[>..] = [],
    one_recvs: aukio::Cell<one_recv>[>..] = [],
    notifieds: aukio::Cell<notified>[>..] = [],
    closers:   aukio::Cell<closer>[>..]   = [],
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
    once = aukio::Oneshot<i64> { .. };
    note = aukio::Notify {};
}

fn main() {
    section("bounded channel, FIFO, a slow consumer");
    aukio::spawn_detached(tasks, producer { 1, 8 });
    aukio::spawn_detached(tasks, consumer { 1, 10 });
    aukio::spawn_detached(tasks, closer { 200 });
    aukio::run(tasks);
    print("held ", aukio_testing::held());

    section("receivers are served in the order they waited");
    let c1 = aukio::spawn(tasks, consumer { 1, 1 });
    let c2 = aukio::spawn(tasks, consumer { 2, 1 });
    let c3 = aukio::spawn(tasks, consumer { 3, 1 });
    aukio::poll_once(tasks, 0);
    for i in 5 { aukio::try_send(chan, Item { i, 0 }); }
    print("len ", aukio::len(chan));
    aukio::poll_once(tasks, 0);
    aukio::close_channel(chan);
    aukio::run(tasks);
    print("totals ", aukio::take_result(tasks.consumers, c1), aukio::take_result(tasks.consumers, c2), aukio::take_result(tasks.consumers, c3));

    section("close wakes waiting senders and receivers");
    for i in 3 { aukio::try_send(chan, Item { i, 0 }); }
    print("full: try_send ", aukio::try_send(chan, Item { 9, 0 }));
    aukio::spawn_detached(tasks, producer { 2, 5 });
    aukio::poll_once(tasks, 0);
    aukio::close_channel(chan);
    var v = Item { 0, 0 };
    print("try_recv after close ", aukio::try_recv(chan, v), " ", v.id, " try_send ", aukio::try_send(chan, Item { 8, 0 }));
    aukio::run(tasks);

    section("oneshot");
    aukio::spawn_detached(tasks, one_recv { 1 });
    aukio::spawn_detached(tasks, one_recv { 2 });
    aukio::poll_once(tasks, 0);
    print("send ", aukio::send_once(once, 42), " again ", aukio::send_once(once, 43));
    aukio::run(tasks);
    aukio::spawn_detached(tasks, one_recv { 3 });
    aukio::run(tasks);
    once = aukio::Oneshot<i64> { .. };
    aukio::spawn_detached(tasks, one_recv { 4 });
    aukio::poll_once(tasks, 0);
    aukio::close_once(once);
    aukio::run(tasks);

    section("notify permits do not stack");
    aukio::notify_one(note);
    aukio::notify_one(note);
    aukio::spawn_detached(tasks, notified { 1 });
    aukio::spawn_detached(tasks, notified { 2 });
    aukio::poll_once(tasks, 10000000);
    aukio::notify_all(note);
    aukio::run(tasks);

    section("notify_all wakes everyone and stores nothing");
    for i in 3 { aukio::spawn_detached(tasks, notified { i }); }
    aukio::poll_once(tasks, 0);
    aukio::notify_all(note);
    aukio::run(tasks);
    aukio::spawn_detached(tasks, notified { 9 });
    aukio::poll_once(tasks, 5000000);
    print("a late waiter still waits: live ", aukio_testing::live());
    aukio::notify_one(note);
    aukio::run(tasks);

    section("a woken receiver that is killed passes the item on");
    let ka = aukio::spawn(tasks, consumer { 1, 0 });
    let kb = aukio::spawn(tasks, consumer { 2, 0 });
    aukio::poll_once(tasks, 0);
    aukio::try_send(chan, Item { 7, 0 });
    aukio::kill(tasks, ka);
    aukio::poll_once(tasks, 0);
    aukio::close_channel(chan);
    aukio::run(tasks);
    print("receiver 2 total ", aukio::take_result(tasks.consumers, kb));

    section("a woken receiver that is cancelled passes the item on");
    let ca = aukio::spawn(tasks, consumer { 1, 0 });
    let cb = aukio::spawn(tasks, consumer { 2, 0 });
    aukio::poll_once(tasks, 0);
    aukio::try_send(chan, Item { 7, 0 });
    aukio::cancel(tasks, ca, 0);
    aukio::poll_once(tasks, 0);
    aukio::close_channel(chan);
    aukio::run(tasks);
    print("totals ", aukio::take_result(tasks.consumers, ca), aukio::take_result(tasks.consumers, cb));

    section("a woken notify waiter that is killed passes the permit on");
    let na = aukio::spawn(tasks, notified { 1 });
    aukio::poll_once(tasks, 0);
    aukio::notify_one(note);
    aukio::kill(tasks, na);
    aukio::poll_once(tasks, 0);
    aukio::spawn_detached(tasks, notified { 2 });
    aukio::run(tasks);
    print("held ", aukio_testing::held());
}
