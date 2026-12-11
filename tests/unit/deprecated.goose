// The pre-namespace coroutine names still work for one release: each forwards to its `aukio::` coroutine, including
// the combinators, the channel coroutines and the frame-literal nesting. The warnings these calls print are expected.
import aukio from "../..";
import platform.aukio;

var chan = aukio::channel<i64>(2);

coro fn old_sleeper() -> i64 yield aukio::Waits resume aukio::Event {
    aukio_sleep(5);
    aukio_sleep_ns(1000000);
    aukio_yield_now();
    return aukio::now() / 1000000;
}

coro fn old_sender() yield aukio::Waits resume aukio::Event {
    for i in 3 { aukio_send(chan, i + 10); }
    aukio::close_channel(chan);
}

coro fn old_receiver() -> i64 yield aukio::Waits resume aukio::Event {
    var sum = 0;
    loop {
        let r = aukio_recv<i64>(chan);
        guard r.ok else { break; }
        sum += r.value;
    }
    return sum;
}

coro fn nap(ms: i64) yield aukio::Waits resume aukio::Event {
    aukio::sleep(ms);
}

coro fn old_timeout() -> bool yield aukio::Waits resume aukio::Event {
    let t = aukio_timeout(10, aukio_select2 { nap { 50 }, nap { 60 } });
    return t.finished;
}

root struct Tasks {
    sleepers:  aukio::Cell<old_sleeper>[>..]  = [],
    senders:   aukio::Cell<old_sender>[>..]   = [],
    receivers: aukio::Cell<old_receiver>[>..] = [],
    timeouts:  aukio::Cell<old_timeout>[>..]  = [],
}
var tasks: Tasks = Tasks { .. };

fn main() {
    aukio_testing::reset(tasks, 1);
    let s = aukio::spawn(tasks, old_sleeper {});
    aukio::spawn_detached(tasks, old_sender {});
    let r = aukio::spawn(tasks, old_receiver {});
    let t = aukio::spawn(tasks, old_timeout {});
    aukio::run(tasks);
    print("old sleeper finished at ", aukio::take_result(tasks.sleepers, s), " ms");
    print("old receiver summed ", aukio::take_result(tasks.receivers, r));
    print("old timeout finished first ", aukio::take_result(tasks.timeouts, t));
}
