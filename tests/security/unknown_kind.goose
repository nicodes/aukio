// Spawning a coroutine the application's task table has no array for must stop the program, not drop the task.
import aukio from "../..";
import platform.aukio;

coro fn known() yield aukio::Waits resume aukio::Event {
    aukio::sleep(1);
}

coro fn unknown() yield aukio::Waits resume aukio::Event {
    aukio::sleep(1);
}

root struct Tasks { knowns: aukio::Cell<known>[>..] = [] }
var tasks: Tasks = Tasks { .. };

fn main() {
    aukio::spawn_detached(tasks, unknown {});
    print("unreachable");
}
