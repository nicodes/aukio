import aukio from "../..";
import platform.aukio;
import tasks;

fn main() {
    conns.push(Conn { 1 });
    conns.push(Conn { 3 });
    aukio::spawn_detached(tasks, fetch_with_deadline { conns[0] });
    aukio::spawn_detached(tasks, first_of { conns[0], conns[1] });
    aukio::run(tasks);
}
