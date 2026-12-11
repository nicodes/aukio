// Two tasks waiting to read one stream is a programming error and must stop the program.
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
    let p = aukio_testing::pipe(8);
    aukio::spawn_detached(tasks, read_it { p.a });
    aukio::spawn_detached(tasks, read_it { p.a });
    aukio::run(tasks);
}
