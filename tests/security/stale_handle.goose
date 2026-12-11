// A handle whose task was taken must stop the program, in every build, not reach a reused slot.
import aukio from "../..";
import platform.aukio;

coro fn quick() -> i64 yield aukio::Waits resume aukio::Event {
    aukio::sleep(1);
    return 3;
}

root struct Tasks { quicks: aukio::Cell<quick>[>..] = [] }
var tasks: Tasks = Tasks { .. };

fn main() {
    let h = aukio::spawn(tasks, quick {});
    aukio::run(tasks);
    print(aukio::take_result(tasks.quicks, h));
    let again = aukio::spawn(tasks, quick {});
    print(again.index == h.index);
    print(aukio::is_done(h));
    print("unreachable");
}
