// A program that waits on the console like Loon does on Windows: the console input handle through `watch_console` and
// `aukio::readable`, and window resizes through `aukio::resized`, beside a timer. The task that wakes reads and
// discards every pending console record before it waits again, as `watch_console` requires. The test harness
// (tests/terminal/conpty_test.py) drives it through a pseudoconsole (ConPTY) and checks each line it prints.
import aukio from "../..";
import platform.aukio;

extern "kernel32" {
    fn GetStdHandle(n: u32) -> u64;
    fn SetConsoleMode(h: u64, mode: u32) -> i32;
    fn GetNumberOfConsoleInputEvents(h: u64, n: u32&) -> i32;
    fn ReadConsoleInputW(h: u64, buf: u8[1280]&, len: u32, nread: u32&) -> i32;
}

var records: i64 = 0;

// Reads every pending console record and prints the typed characters. Returns the number of records read and sets
// `quit` when the character `q` was typed.
fn drain(h: u64, quit: bool&) -> i64 {
    var buf: u8[1280] = [0; 1280];
    var total = 0;
    loop {
        var pending: u32 = 0;
        GetNumberOfConsoleInputEvents(h, pending);
        if pending == 0 { return total; }
        var got: u32 = 0;
        if ReadConsoleInputW(h, buf, 64, got) == 0 { return total; }
        for i in got as i64 {
            let at = i * 20;
            let kind = (buf[at] as i64) | ((buf[at + 1] as i64) << 8);
            total += 1;
            // KEY_EVENT: bKeyDown at 4, the character at 14.
            if kind == 1 && buf[at + 4] != 0 {
                let ch = (buf[at + 14] as i64) | ((buf[at + 15] as i64) << 8);
                if ch != 0 { print("key ", ch); }
                if ch == 113 { quit = true; }
            }
        }
    }
}

coro fn keys(src: aukio::Source) -> i64 yield aukio::Waits resume aukio::Event {
    let h = GetStdHandle(4294967286);
    var total = 0;
    var quit = false;
    loop {
        let e = aukio::readable(src);
        if e != aukio::Err.Ok { print("keys stopped ", e); return total; }
        total += drain(h, quit);
        if quit { return total; }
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

coro fn beat(ms: i64) yield aukio::Waits resume aukio::Event {
    for i in 3 {
        aukio::sleep(ms);
        print("beat ", i);
    }
}

root struct Tasks {
    keys:    aukio::Cell<keys>[>..]    = [],
    resizes: aukio::Cell<resizes>[>..] = [],
    beats:   aukio::Cell<beat>[>..]    = [],
}
var tasks: Tasks = Tasks { .. };

fn main() {
    let h = GetStdHandle(4294967286);
    // ENABLE_WINDOW_INPUT only: no line input, no echo; resizes arrive as records.
    SetConsoleMode(h, 8);
    var quit = false;
    drain(h, quit);
    let src = aukio::watch_console();
    let k = aukio::spawn(tasks, keys { src });
    let r = aukio::spawn(tasks, resizes {});
    aukio::spawn_detached(tasks, beat { 300 });
    print("ready");
    // A host-driven loop: wait_until in slices until the keys task has seen `q`.
    while !aukio::is_done(k) { aukio::wait_until(tasks, aukio::now() + 20000000); }
    print("keys done ", aukio::take_result(tasks.keys, k));
    aukio::cancel(tasks, r, 0);
    aukio::poll(tasks);
    print("resizes ", aukio::take_result(tasks.resizes, r));
    aukio::unwatch(src);
    print("bye");
}
