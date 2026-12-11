// Combinators whose children wait on more than eight interests together stop with a message, not silently.
import aukio from "../..";
import platform.aukio;

struct Item { id: i64 }
var chan = aukio::channel<Item>(2);

coro fn too_wide() yield aukio::Waits resume aukio::Event {
    let s = aukio::select3(
        aukio::select3 { aukio::recv<Item> { chan }, aukio::recv<Item> { chan }, aukio::recv<Item> { chan } },
        aukio::select3 { aukio::recv<Item> { chan }, aukio::recv<Item> { chan }, aukio::recv<Item> { chan } },
        aukio::select3 { aukio::recv<Item> { chan }, aukio::recv<Item> { chan }, aukio::recv<Item> { chan } });
    print("unreachable ", s.which);
}

root struct Tasks { wides: aukio::Cell<too_wide>[>..] = [] }
var tasks: Tasks = Tasks { .. };

fn main() {
    aukio::spawn_detached(tasks, too_wide {});
    aukio::run(tasks);
}
