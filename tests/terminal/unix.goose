// A program that waits on a terminal like Loon does: standard input through `watch_fd(0)` and `aukio::readable`, window
// resizes through `aukio::resized`, and Ctrl+C through `aukio::signal`, all in one task table beside a timer. The test
// harness (tests/terminal/pty_test.py) drives it through a pseudo-terminal and checks each line it prints.
import aukio from "../..";
import platform.aukio;
import os;

extern "tc" {
    fn read(fd: i32, buf: u8[64]&, n: u64) -> i64;
    fn sigprocmask(how: i32, set: u64, old: u8[128]&) -> i32;
}

// Reads standard input, printing the number of bytes and the first one, until the byte `q`.
coro fn keys(src: aukio::Source) -> i64 yield aukio::Waits resume aukio::Event {
    var buf: u8[64] = [0; 64];
    var total = 0;
    loop {
        let e = aukio::readable(src);
        if e != aukio::Err.Ok { print("keys stopped ", e); return total; }
        let n = read(0, buf, 64);
        if n <= 0 { print("end of input"); return total; }
        total += n;
        print("read ", n, " first ", buf[0]);
        for i in n { if buf[i] == 113 { return total; } }
    }
}

coro fn resizes() -> i64 yield aukio::Waits resume aukio::Event {
    var n = 0;
    loop {
        let e = aukio::resized();
        if e != aukio::Err.Ok { print("resizes stopped ", e); return n; }
        n += 1;
        print("resized ", n);
    }
}

// The number of the user signal 1: 10 on Linux, 30 on macOS. The harness passes it as the first argument.
var usr1: i32 = 10;

// Waits for the interrupt signal, reporting the mask around each wait. The user signal 1 is the one the harness
// blocked before starting this program.
coro fn signals() -> i64 yield aukio::Waits resume aukio::Event {
    var n = 0;
    loop {
        let e = aukio::signal(2);
        if e != aukio::Err.Ok { print("signals stopped ", e); return n; }
        n += 1;
        print("interrupt ", n, " blocked now ", blocked(2), " user1 blocked ", blocked(usr1));
    }
}

coro fn user1() -> i64 yield aukio::Waits resume aukio::Event {
    let e = aukio::signal(usr1);
    print("user1 ", e, " still blocked ", blocked(usr1));
    return 1;
}

coro fn beat(ms: i64) yield aukio::Waits resume aukio::Event {
    for i in 3 {
        aukio::sleep(ms);
        print("beat while waiting: interrupt blocked ", blocked(2), " resize blocked ", blocked(28));
    }
}

root struct Tasks {
    keys:    aukio::Cell<keys>[>..]    = [],
    resizes: aukio::Cell<resizes>[>..] = [],
    signals: aukio::Cell<signals>[>..] = [],
    user1:   aukio::Cell<user1>[>..]   = [],
    beats:   aukio::Cell<beat>[>..]    = [],
}
var tasks: Tasks = Tasks { .. };

// True when the signal is blocked in this process right now.
fn blocked(signo: i32) -> bool {
    var mask: u8[128] = [0; 128];
    sigprocmask(0, 0, mask);
    let bit = (signo - 1) as i64;
    return (mask[bit / 8] >> (bit % 8)) & 1 == 1;
}

fn main() {
    let values = args();
    if values.len > 1 && values[1] == "30" { usr1 = 30; }
    let original = aukio::original_signal_mask();
    let bit = (usr1 - 1) as i64;
    print("original mask: interrupt ", (original.bytes[0] >> 1) & 1, " user1 ", (original.bytes[bit / 8] >> (bit % 8)) & 1);
    print("blocked at start: interrupt ", blocked(2), " user1 ", blocked(usr1));
    let src = aukio::watch_fd(0);
    let k = aukio::spawn(tasks, keys { src });
    let r = aukio::spawn(tasks, resizes {});
    let s = aukio::spawn(tasks, signals {});
    let u = aukio::spawn(tasks, user1 {});
    aukio::spawn_detached(tasks, beat { 400 });
    print("ready");
    // A host-driven loop: wait_until in slices until the keys task has seen `q`.
    while !aukio::is_done(k) { aukio::wait_until(tasks, aukio::now() + 20000000); }
    print("keys done ", aukio::take_result(tasks.keys, k));
    aukio::cancel(tasks, r, 0);
    aukio::cancel(tasks, s, 0);
    aukio::poll(tasks);
    print("resizes ", aukio::take_result(tasks.resizes, r), " interrupts ", aukio::take_result(tasks.signals, s));
    print("blocked at end: interrupt ", blocked(2), " user1 ", blocked(usr1));
    aukio::unwatch(src);
    print("bye");
}
