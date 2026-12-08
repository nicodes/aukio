// main.goose
import aukio from "../..";
import platform.aukio;
import tasks;

fn main() {
    aukio::spawn_detached(tasks, blink { 250 });
    // A real game loop runs forever at 60 frames a second (a budget of 16_600_000 ns). This one runs five frames of
    // 100 ms, so that the printed output does not depend on how exactly the machine keeps time.
    for _ in 5 {
        let frame_start = aukio::now();
        update_game();                                   // the game's own fixed step
        draw_frame();
        // Give aukio whatever is left of the frame: it runs ready tasks, fires due timers and polls the
        // operating system, and returns by the end of the budget. A negative budget (an overrun frame) is
        // treated as zero: run what is ready, poll without blocking.
        aukio::poll_once(tasks, 100_000_000 - (aukio::now() - frame_start));
    }
}
