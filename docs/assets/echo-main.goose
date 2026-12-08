// main.goose
import aukio from "../..";
import platform.aukio;
import tasks;

fn main() {
    aukio::spawn_detached(tasks, accept_loop { 7878 });
    aukio::run(tasks);
}
