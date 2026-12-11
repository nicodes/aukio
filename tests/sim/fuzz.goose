// The wake-protocol fuzzer: random tasks that sleep, select, time out, send, receive, wait on a notify and are
// cancelled or killed at random, over many seeds, with the runtime's invariants checked after every poll. After each
// seed every timer, wait entry and slot must be gone (N-LEAK-1). A failing run is reproduced by its seed.
import aukio from "../..";
import platform.aukio;

struct Item { id: i64 }
var chan = aukio::channel<Item>(4);
var note = aukio::Notify {};
var rng:      u64 = 1;
var done_ops: i64 = 0;

fn next() -> u64 {
    rng ^= rng >> 12;
    rng ^= rng << 25;
    rng ^= rng >> 27;
    return rng * 2685821657736338717;
}

fn below(n: i64) -> i64 { return (next() >> 33) as i64 % n; }

// One random operation per round.
coro fn worker(rounds: i64) yield aukio::Waits resume aukio::Event {
    for r in rounds {
        let op = below(8);
        if op == 0 { aukio::sleep(below(40)); }
        else if op == 1 { aukio::sleep_ns(below(3000000)); }
        else if op == 2 { aukio::select2(aukio::sleep { below(30) }, aukio::recv<Item> { chan }); }
        else if op == 3 { aukio::timeout(below(30), aukio::recv<Item> { chan }); }
        else if op == 4 { aukio::send<Item>(chan, Item { r }); }
        else if op == 5 { aukio::timeout(below(30), aukio::notified { note }); }
        else if op == 6 { aukio::yield_now(); }
        else { aukio::select2(aukio::notified { note }, aukio::sleep { below(20) }); }
        done_ops += 1;
    }
}

root struct Tasks { workers: aukio::Cell<worker>[>..] = [] }
var tasks: Tasks = Tasks { .. };

fn reset_channel() {
    chan.head = 0;
    chan.len = 0;
    chan.closed = false;
    chan.receivers = 0;
    chan.senders = 0;
    note = aukio::Notify {};
}

fn run_seed(seed: i64) {
    aukio_testing::reset(tasks, seed);
    reset_channel();
    rng = (seed as u64) * 2654435761 + 88172645463325252;
    // Detached tasks free their own slots, so a kill or a grace timer cannot leave a stale handle behind; the fuzzer
    // keeps raw tokens, which the untyped cancel and kill accept even after the task is gone.
    var tokens: u64[>..] = [];
    let n = 3 + below(12);
    for i in n {
        let h = aukio::spawn(tasks, worker { 4 + below(20) });
        tokens.push(aukio::token_of(h));
        aukio::detach(tasks, h);
    }
    var step = 0;
    while aukio::wait_until(tasks, aukio::now() + below(5000000)).live > 0 {
        aukio_testing::check_invariants();
        step += 1;
        let pick = below(n);
        let what = below(12);
        if what == 0 { aukio::detail_cancel(tokens[pick], below(30)); }
        else if what == 1 { aukio::detail_kill(tokens[pick]); }
        else if what == 2 { aukio::notify_one(note); }
        else if what == 3 { aukio::notify_all(note); }
        else if what == 4 { aukio::close_channel(chan); }
        else if what == 5 { var out = Item { 0 }; aukio::try_recv(chan, out); }
        aukio_testing::check_invariants();
        if step > 100000 { aukio::dump(tasks); assert(false); }
    }
    aukio_testing::check_invariants();
    assert(aukio_testing::held() == 0);
    assert(aukio_testing::live() == 0);
    assert(aukio_testing::slots_in_use() == 0);
}

fn main() {
    let seeds = 2000;
    for s in seeds { run_seed(s + 1); }
    print("fuzz: ", seeds, " seeds, ", done_ops, " operations, no leaks");
}
