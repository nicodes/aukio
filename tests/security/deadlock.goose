// When every task waits for something that can never happen, run must say so and stop, not hang.
import aukio from "../..";
import platform.aukio;

struct Item { id: i64 }
var chan = aukio::channel<Item>(2);

coro fn stuck() yield aukio::Waits resume aukio::Event {
    let r = aukio::recv<Item>(chan);
    print("unreachable ", r.ok);
}

root struct Tasks { stucks: aukio::Cell<stuck>[>..] = [] }
var tasks: Tasks = Tasks { .. };

fn main() {
    aukio::spawn_detached(tasks, stuck {});
    aukio::run(tasks);
}
