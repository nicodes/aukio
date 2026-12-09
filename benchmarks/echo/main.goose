// main.goose: an echo server for the comparison benchmark. Build it in release mode and give it the port:
//     goose build benchmarks/echo/main.goose -o aukio-echo && ./aukio-echo 7878
import aukio from "../..";
import platform.aukio;
import os;
import tasks;

fn main() {
    let values = args();
    var port: u16 = 7878;
    if values.len > 1 {
        var p = 0;
        for i in values[1].len { p = p * 10 + (values[1][i] - '0'); }
        port = p as! u16;
    }
    aukio::spawn_detached(tasks, accept_loop { port });
    aukio::run(tasks);
}
