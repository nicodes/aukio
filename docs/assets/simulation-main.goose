// main.goose
import aukio from "../..";
import platform.aukio;
import tasks;

fn main() {
    // Choose the simulation backend with a seed: the same seed makes the same run, byte for byte.
    aukio_testing::use_sim(42);
    aukio_testing::faults(42, aukio_testing::Faults { again: 200, short_io: 300, reset: 0 });
    let p = aukio_testing::pipe(8);
    let s = aukio::spawn(tasks, server { p.b });
    let c = aukio::spawn(tasks, client { p.a, 3 });
    aukio::run(tasks);
    print("the server echoed ", aukio::take_result(tasks.servers, s), " bytes, the client read ", aukio::take_result(tasks.clients, c));
    print("the runtime holds ", aukio_testing::held(), " timers, wait entries and streams");
}
