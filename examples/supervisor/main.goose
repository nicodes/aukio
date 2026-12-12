import aukio from "../..";
import platform.aukio;
import tasks;

fn main() {
    aukio::spawn_detached(tasks, supervise {});
    aukio::run(tasks);
}
