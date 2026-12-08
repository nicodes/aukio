// main.goose
import aukio from "../..";
import platform.aukio;
import tasks;

fn main() {
    aukio::spawn_detached(tasks, blink { 50 });
    // The literal example loops forever; this one stops after six frames so it can be tested.
    for _ in 6 {
        let frame_start = aukio::now();
        update_game();                                   // the game's own fixed step
        draw_frame();
        // Give aukio whatever is left of a 16.6 ms frame: it runs ready tasks, fires due
        // timers and polls the OS, and returns by the end of the budget. A negative budget
        // (an overrun frame) is treated as zero: run what is ready, poll without blocking.
        aukio::poll_once(tasks, 16_600_000 - (aukio::now() - frame_start));
    }
}
