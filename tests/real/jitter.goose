// The 60 Hz pacing test: a task ticking every 16.667 ms, and a game loop that gives `poll_once` the rest of each
// frame, must keep their frame intervals within 1 ms of the period at the 99th percentile on an idle machine. The
// first argument `gate` fails the program when the target is missed; `report` only prints the numbers (macOS
// virtual machines are too noisy to judge). A noisy neighbour can spoil one run, so each measurement is tried up to
// three times and passes when any attempt meets the target; every attempt is printed.
import aukio from "../..";
import platform.aukio;
import os;

let PERIOD:    i64 = 16666667;
let FRAMES:    i64 = 300;
let TOLERANCE: i64 = 1000000;

var stamps: i64[>..] = [];

coro fn pacer() yield aukio::Waits resume aukio::Event {
    var next = aukio::now() + PERIOD;
    stamps.push(aukio::now());
    for i in FRAMES {
        next = aukio_tick(next, PERIOD, aukio::Missed.Burst);
        stamps.push(aukio::now());
    }
}

root struct Tasks { pacers: aukio::Cell<pacer>[>..] = [] }
var tasks: Tasks = Tasks { .. };

fn sort(a: i64[>..]&) {
    for i in 1..a.len {
        let key = a[i];
        var j = i - 1;
        while j >= 0 && a[j] > key {
            a[j + 1] = a[j];
            j -= 1;
        }
        a[j + 1] = key;
    }
}

fn magnitude(x: i64) -> i64 { if x < 0 { return 0 - x; } return x; }

// Prints the interval statistics of `stamps` and returns the 99th percentile of the deviation from the period.
fn analyse(label: const u8[:]) -> i64 {
    var intervals:  i64[>..] = [];
    var deviations: i64[>..] = [];
    for i in 1..stamps.len {
        let d = stamps[i] - stamps[i - 1];
        intervals.push(d);
        deviations.push(magnitude(d - PERIOD));
    }
    sort(intervals);
    sort(deviations);
    let n = intervals.len;
    let p99 = deviations[(n * 99) / 100];
    print("JITTER ", label, ": frames ", n, ", interval us min/median/max ", intervals[0] / 1000, "/", intervals[n / 2] / 1000, "/",
          intervals[n - 1] / 1000, ", deviation us median/p99/max ", deviations[n / 2] / 1000, "/", p99 / 1000, "/", deviations[n - 1] / 1000);
    return p99;
}

fn with_run() -> i64 {
    stamps.clear();
    aukio::spawn_detached(tasks, pacer {});
    aukio::run(tasks);
    return analyse("a ticking task under run");
}

// A game loop: its own fixed step, then the rest of the frame to aukio. The frame starts are what a player sees.
fn with_poll_once() -> i64 {
    stamps.clear();
    var frame = aukio::now();
    stamps.push(frame);
    for i in FRAMES {
        // The game's own work for the frame would go here.
        let target = frame + PERIOD;
        aukio::poll_once(tasks, target - aukio::now());
        frame = target;
        stamps.push(aukio::now());
    }
    return analyse("a game loop under poll_once");
}

fn attempts(name: const u8[:], gate: bool, which: i64) -> bool {
    for k in 3 {
        let p99 = if which == 0 { with_run() } else { with_poll_once() };
        if p99 <= TOLERANCE {
            print("PASS ", name, " attempt ", k + 1, ": p99 deviation ", p99 / 1000, " us within ", TOLERANCE / 1000, " us");
            return true;
        }
        print("MISS ", name, " attempt ", k + 1, ": p99 deviation ", p99 / 1000, " us");
    }
    return !gate;
}

fn main() {
    let values = args();
    assert(values.len == 2);
    let gate = values[1] == "gate";
    assert(gate || values[1] == "report");
    let a = attempts("run", gate, 0);
    let b = attempts("poll_once", gate, 1);
    if !a || !b {
        print("FAIL: the 60 Hz target was missed");
        assert(false);
    }
    print("done");
}
