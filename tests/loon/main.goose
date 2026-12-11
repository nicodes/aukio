// An Aukio program that also uses Loon, with the signal agreement (plan 3.16): Aukio owns the process's signals,
// `loon_terminal::external_signals` tells Loon so, and a child that Loon starts gets the mask the process had before Aukio
// blocked anything. tools/fleet.py runs this against a clone of Loon (it imports it from .artifacts/fleet/loon), on
// Linux and macOS.
import aukio from "../..";
import loon from "../../.artifacts/fleet/loon";
import loon.terminal;
import platform.aukio;
import platform.loon;

extern "tc" {
    fn getpid() -> i32;
    fn kill(id: i32, signal: i32) -> i32;
}

// Waits for Ctrl+C, the way a game loop would, and reports it to Loon.
coro fn waiter() -> i64 yield aukio::Waits resume aukio::Event {
    let e = aukio::signal(2);
    print("aukio saw the interrupt: ", e);
    loon_terminal::interrupt_request(loon_terminal::Interruption.Interrupt);
    print("loon records it: ", loon_terminal::interruption());
    return 1;
}

// While the waiter waits, SIGINT is blocked in this process. A child started through Loon must not inherit that: its own
// `kill -INT` ends it (status 130) instead of staying pending.
coro fn runner() -> i64 yield aukio::Waits resume aukio::Event {
    aukio::sleep(20);
    let status = loon_terminal::run_attached("/bin/sh", ["-c", "kill -INT $$; exit 3"]);
    print("child status: ", status);
    kill(getpid(), 2);
    return status;
}

root struct Tasks {
    waiters: aukio::Cell<waiter>[>..] = [],
    runners: aukio::Cell<runner>[>..] = [],
}
var tasks: Tasks = Tasks { .. };

fn main() {
    loon_terminal::external_signals(aukio::original_signal_mask().bytes[..]);
    let w = aukio::spawn(tasks, waiter {});
    let r = aukio::spawn(tasks, runner {});
    aukio::run(tasks);
    print("done ", aukio::take_result(tasks.waiters, w), " ", aukio::take_result(tasks.runners, r));
}
