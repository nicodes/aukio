// main.goose
import aukio from "../..";
import platform.aukio;
import tasks;

fn main() {
    aukio_testing::use_sim(1);                       // a simulated network: remove this line to use real sockets
    let text = "hello, server";
    for i in text.len { io[64 + i] = text[i]; }
    aukio::spawn_detached(tasks, server { 7878, 250 });
    let f = aukio::spawn(tasks, fetch { 7878, text.len });
    aukio::run(tasks);
    print("echoed ", aukio::take_result(tasks.fetches, f), " bytes");
}
