// main.goose
import aukio from "../..";
import platform.aukio;
import tasks;

fn main() {
    aukio::spawn_detached(tasks, blink { 500 });
    // A real game loop runs forever at 60 frames a second (a budget of 16_600_000 ns). This one runs five frames of
    // 200 ms, so that the printed output does not depend on how exactly the machine keeps time.
    for _ in 5 {
        let frame_start = aukio::now();
        update_game();                                   // the game's own fixed step
        draw_frame();
        // Let aukio run ready tasks, fire due timers and poll the operating system for at most the budget.
        // How a game loop paces itself around this call is still being designed, so treat it as provisional.
        aukio::poll_once(tasks, 200_000_000 - (aukio::now() - frame_start));
    }
}
