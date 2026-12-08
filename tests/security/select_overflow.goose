// Combinators whose children wait on more than eight interests together stop with a message, not silently.
import aukio from "../..";
import platform.aukio;

struct Item { id: i64 }
var chan = aukio::channel<Item>(2);

coro fn too_wide() yield aukio::Waits resume aukio::Event {
    let s = aukio_select3(
        aukio_select3 { aukio_recv<Item> { chan }, aukio_recv<Item> { chan }, aukio_recv<Item> { chan } },
        aukio_select3 { aukio_recv<Item> { chan }, aukio_recv<Item> { chan }, aukio_recv<Item> { chan } },
        aukio_select3 { aukio_recv<Item> { chan }, aukio_recv<Item> { chan }, aukio_recv<Item> { chan } });
    print("unreachable ", s.which);
}

root struct Tasks { wides: aukio::Cell<too_wide>[>..] = [] }
var tasks: Tasks = Tasks { .. };

fn main() {
    aukio::spawn_detached(tasks, too_wide {});
    aukio::run(tasks);
}
