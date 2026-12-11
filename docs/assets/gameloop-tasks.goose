// tasks.goose: a game and its loop. The game owns its simulation and its gameplay scripts; Aukio only waits.
//
// A gameplay script is an ordinary Goose coroutine with the game's own protocol (what it asks for, what it is told),
// not an Aukio task. The game resumes it exactly once per tick, so what it does depends on the tick count and nothing
// else: it cannot call `aukio::sleep` or any other Aukio wait (the compiler rejects it), and a replay of the same input
// repeats it exactly. Aukio tasks are for what really waits: files, sockets, timers, and background work.
struct Act { dx: i64 }
struct Sense { speed: i64 }

// A patrol that walks one step per tick for `steps` ticks, then finishes with the distance it walked.
coro fn patrol(steps: i64) -> i64 yield Act resume Sense {
    var walked = 0;
    for i in steps {
        let sense = yield Act { 1 };
        walked += sense.speed;
    }
    return walked;
}

var script: patrol = patrol { 3 };
var script_alive = true;
var x = 0;
var loaded = false;

// Resumes the script exactly once for this tick.
fn update_game(tick: i64) {
    if !script_alive { return; }
    let act, more = resume(script, Sense { 1 });
    if more {
        x += act.dx;
    } else {
        script_alive = false;
        print("tick ", tick, " patrol finished after ", result(script));
    }
}

fn draw_frame(tick: i64) { print("tick ", tick, " x ", x, " loaded ", loaded); }

// Background work for an Aukio task: it runs in the time `wait_until` has before the next tick, and gives the thread
// back at every yield.
coro fn load(chunks: i64) yield aukio::Waits resume aukio::Event {
    for i in chunks { aukio::yield_now(); }
    loaded = true;
}

root struct Tasks { loads: aukio::Cell<load>[>..] = [] }
var tasks: Tasks = Tasks { .. };
