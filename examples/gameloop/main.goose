// main.goose
import aukio from "../..";
import platform.aukio;
import tasks;

// One tick of a 60 Hz game, in nanoseconds: 1/60 s rounded to the nanosecond.
let PERIOD: i64 = 16_666_667;

fn main() {
    aukio::spawn_detached(tasks, load { 3 });
    // Pace the loop by absolute deadlines: `next += PERIOD`, never "whatever time is left", so a late frame does not
    // push every later frame back. wait_until runs ready tasks, fires timers and waits for the operating system until
    // the deadline, and returns early if input arrives or a task calls `aukio::wake_host()`.
    var next = aukio::now() + PERIOD;
    for tick in 1..6 {
        aukio::wait_until(tasks, next);
        next += PERIOD;
        update_game(tick);                               // one update per tick, scripts resumed inside it
        draw_frame(tick);
    }
}
