// Taking the result of a task that has not finished must stop the program, not read a stale frame.
import aukio from "../..";
import platform.aukio;

coro fn slow() -> i64 yield aukio::Waits resume aukio::Event {
    aukio::sleep(10);
    return 7;
}

root struct Tasks { slows: aukio::Cell<slow>[>..] = [] }
var tasks: Tasks = Tasks { .. };

fn main() {
    let h = aukio::spawn(tasks, slow {});
    print(aukio::take_result(tasks.slows, h));
}
