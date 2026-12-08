import aukio from "../..";
import platform.aukio;
import tasks;

fn main() {
    aukio::spawn_detached(tasks, producer {});
    aukio::spawn_detached(tasks, consumer {});
    aukio::run(tasks);
}
