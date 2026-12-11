// A copy of a closed stream must stop the program instead of reaching whatever reuses its slot.
import aukio from "../..";
import platform.aukio;

var io: u8[8] = [0; 8];

coro fn read_it(s: aukio::TcpStream) -> i64 yield aukio::Waits resume aukio::Event {
    let r = aukio::read(s, io[..]);
    return r.n;
}

root struct Tasks { reads: aukio::Cell<read_it>[>..] = [] }
var tasks: Tasks = Tasks { .. };

fn main() {
    var p = aukio_testing::pipe(8);
    let copy = p.a;
    aukio::close(p.a);
    let other = aukio_testing::pipe(8);
    aukio::spawn_detached(tasks, read_it { copy });
    aukio::run(tasks);
    print("unreachable");
}
