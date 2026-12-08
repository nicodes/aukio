// Q2a: Windows console input without a thread, under ConPTY. Driven by conpty_harness.py via MARK lines.
import stats;

extern "kernel32" {
    fn GetStdHandle(n: u32) -> u64;
    fn GetConsoleMode(h: u64, mode: u32&) -> i32;
    fn SetConsoleMode(h: u64, mode: u32) -> i32;
    fn WaitForSingleObject(h: u64, ms: u32) -> u32;
    fn GetNumberOfConsoleInputEvents(h: u64, n: u32&) -> i32;
    fn ReadConsoleInputW(h: u64, buf: u8[1280]&, len: u32, nread: u32&) -> i32;
    fn QueryPerformanceCounter(v: i64&) -> i32;
    fn QueryPerformanceFrequency(v: i64&) -> i32;
    fn GetLastError() -> u32;
    fn CreateWaitableTimerExW(attrs: u64, name: u64, flags: u32, access: u32) -> u64;
    fn SetWaitableTimer(h: u64, due: i64&, period: i32, completion: u64, arg: u64, resume: i32) -> i32;
    fn WaitForMultipleObjects(n: u32, hs: u64[2]&, all: i32, ms: u32) -> u32;
}
extern "winmm" {
    fn timeBeginPeriod(ms: u32) -> u32;
    fn timeEndPeriod(ms: u32) -> u32;
}

var g_fail: i32 = 0;
var g_freq: i64 = 1;
var c_keydown: i64 = 0;
var c_keyup: i64 = 0;
var c_resize: i64 = 0;
var c_focus: i64 = 0;
var c_mouse: i64 = 0;
var c_menu: i64 = 0;
var c_chars: i64 = 0;
var c_last_char: i64 = 0;
var c_last_w: i64 = 0;
var c_last_h: i64 = 0;

fn check(name: const u8[:], ok: bool) {
    if ok { print("PASS ", name); } else { print("FAIL ", name); g_fail += 1; }
}

fn now_ns() -> i64 {
    var c: i64 = 0;
    QueryPerformanceCounter(c);
    return (c / g_freq) * 1000000000 + (c % g_freq) * 1000000000 / g_freq;
}
fn ms_since(t0: i64) -> i64 { return (now_ns() - t0) / 1000000; }

fn u16at(b: u8[1280]&, off: i64) -> i64 { return b[off] | (b[off + 1] << 8); }

fn reset_counts() {
    c_keydown = 0; c_keyup = 0; c_resize = 0; c_focus = 0; c_mouse = 0; c_menu = 0; c_chars = 0;
}

// Read every pending record. Returns the number of records read.
fn drain(h: u64) -> i64 {
    var total: i64 = 0;
    var buf: u8[1280] = [0; 1280];
    loop {
        var n: u32 = 0;
        GetNumberOfConsoleInputEvents(h, n);
        if n == 0 { break; }
        var got: u32 = 0;
        let ok = ReadConsoleInputW(h, buf, 64, got);
        if ok == 0 { print("ReadConsoleInputW failed lasterror=", GetLastError()); break; }
        for i in got as i64 {
            let off = i * 20;
            let t = u16at(buf, off);
            total += 1;
            if t == 1 {
                let down = (buf[off + 4] as i64) != 0;
                if down { c_keydown += 1; c_last_char = u16at(buf, off + 14); } else { c_keyup += 1; }
                if down && u16at(buf, off + 14) != 0 { c_chars += 1; }
            } else if t == 2 { c_mouse += 1; }
            else if t == 4 { c_resize += 1; c_last_w = u16at(buf, off + 4); c_last_h = u16at(buf, off + 6); }
            else if t == 8 { c_menu += 1; }
            else if t == 16 { c_focus += 1; }
        }
    }
    return total;
}

fn pending(h: u64) -> i64 { var n: u32 = 0; GetNumberOfConsoleInputEvents(h, n); return n; }

fn summary() {
    print("  records: keydown=", c_keydown, " keyup=", c_keyup, " resize=", c_resize, " focus=", c_focus, " mouse=", c_mouse, " menu=", c_menu, " last_char=", c_last_char, " size=", c_last_w, "x", c_last_h);
}

// count wake-ups (non-timeout) over `dur_ms` using wait timeout `to` ms; no draining
fn spin_loop(h: u64, dur_ms: i64, to: u32) -> i64 {
    let t0 = now_ns();
    var iters = 0; var wakes = 0;
    while ms_since(t0) < dur_ms {
        let r = WaitForSingleObject(h, to);
        iters += 1;
        if r == 0 { wakes += 1; }
    }
    print("  loop over ", dur_ms, " ms, wait timeout ", to, " ms: iterations=", iters, " signalled=", wakes);
    return iters;
}

fn main() {
    QueryPerformanceFrequency(g_freq);
    let h = GetStdHandle(4294967286); // STD_INPUT_HANDLE
    var mode: u32 = 0;
    let gm = GetConsoleMode(h, mode);
    print("stdin handle=", h, " GetConsoleMode ok=", gm, " mode=", mode, " lasterror=", GetLastError());
    check("stdin is a console (GetConsoleMode succeeds)", gm != 0);
    SetConsoleMode(h, 8); // ENABLE_WINDOW_INPUT only: no line input, no echo
    let init = drain(h);
    print("initial records drained: ", init);
    summary();
    reset_counts();

    // Phase 1: idle timeout
    print("MARK idle_start");
    let t1 = now_ns();
    let r1 = WaitForSingleObject(h, 500);
    let e1 = ms_since(t1);
    print("idle wait(500) -> ", r1, " after ", e1, " ms (WAIT_TIMEOUT=258)");
    check("2a idle: times out (258) at ~500 ms", r1 == 258 && e1 >= 480 && e1 <= 700);
    print("MARK idle_done");

    // Phase 2: typed input wakes the wait
    print("MARK wait_typed");
    let t2 = now_ns();
    let r2 = WaitForSingleObject(h, 10000);
    let e2 = ms_since(t2);
    print("typed wait(10000) -> ", r2, " after ", e2, " ms (WAIT_OBJECT_0=0); pending records ", pending(h));
    let n2 = drain(h);
    print("  drained ", n2, " records");
    summary();
    check("2a typed key wakes the wait (0) and yields a key record 'a'", r2 == 0 && c_keydown >= 1 && c_last_char == 97);
    reset_counts();
    print("MARK typed_done");

    // Phase 3: after draining, no spin
    let it3 = spin_loop(h, 1500, 100);
    check("2a after drain, 1.5 s of wait(100) -> ~15 iterations, none signalled", it3 >= 13 && it3 <= 17);

    // Phase 4: resize record; control without draining, then drain
    print("MARK wait_resize");
    let t4 = now_ns();
    let r4 = WaitForSingleObject(h, 10000);
    print("resize wait(10000) -> ", r4, " after ", ms_since(t4), " ms; pending records ", pending(h));
    check("2a resize wakes the wait", r4 == 0);
    print("  control (records NOT drained): loop of wait(50) for 300 ms");
    let it4a = spin_loop(h, 300, 50);
    print("  spin iterations without draining: ", it4a, " (>>6 means the loop spins until records are read)");
    let n4 = drain(h);
    print("  drained ", n4, " records");
    summary();
    check("2a resize record decoded (WINDOW_BUFFER_SIZE_EVENT)", c_resize >= 1);
    reset_counts();
    let it4b = spin_loop(h, 1500, 100);
    check("2a after draining resize, no spin (~15 iterations)", it4b >= 13 && it4b <= 17);
    print("MARK resize_done");

    // Phase 5: focus record, if ConPTY produces one from CSI I / CSI O
    print("MARK wait_focus");
    let t5 = now_ns();
    let r5 = WaitForSingleObject(h, 3000);
    print("focus wait(3000) -> ", r5, " after ", ms_since(t5), " ms; pending ", pending(h));
    if r5 == 0 {
        let n5 = drain(h);
        summary();
        print("  drained ", n5, " records (focus=", c_focus, ")");
        // CSI I then CSI O are sent 0.3 s apart: keep waiting and draining until the console is quiet for 700 ms
        var more = 0;
        loop {
            let rq = WaitForSingleObject(h, 700);
            if rq != 0 { break; }
            more += 1;
            drain(h);
        }
        summary();
        print("  additional wakes while draining the focus-out record: ", more);
        check("2a focus-in and focus-out records both arrive as console records (focus=2)", c_focus == 2);
        let it5 = spin_loop(h, 1000, 100);
        check("2a after draining all focus records, no spin (~10 iterations in 1 s)", it5 >= 8 && it5 <= 11);
    } else {
        print("INFO ConPTY produced no console record from CSI I / CSI O in this setup");
    }
    reset_counts();
    print("MARK focus_done");

    // Phase 6a: 60 Hz loop waiting on the console handle with a millisecond timeout and timeBeginPeriod(1)
    timeBeginPeriod(1);
    let period: i64 = 16666667;
    var ts: i64[>..] = [];
    var next = now_ns();
    ts.push(next);
    var wakes = 0;
    for k in 600 {
        next += period;
        var d = next - now_ns();
        while d > 0 {
            let ms = ((d + 999999) / 1000000) as u32;
            let r = WaitForSingleObject(h, ms);
            if r == 0 { wakes += 1; drain(h); }
            d = next - now_ns();
        }
        ts.push(now_ns());
    }
    print("60 Hz loop (ms timeout) console wakes (should be 0): ", wakes);
    st_jitter("windows 60 Hz = WaitForSingleObject(console, ms) + timeBeginPeriod(1), under ConPTY", ts, period, 1000000);

    // Phase 6b: console handle + one-shot high-resolution waitable timer in one WaitForMultipleObjects
    let tm = CreateWaitableTimerExW(0, 0, 2, 0x1F0003);
    print("high-resolution timer handle=", tm);
    var ts2: i64[>..] = [];
    var next2 = now_ns();
    ts2.push(next2);
    var wakes2 = 0; var timer_wakes = 0;
    var hs: u64[2] = [h, tm];
    for k in 600 {
        next2 += period;
        var d = next2 - now_ns();
        if d > 0 {
            var due: i64 = 0 - d / 100;
            SetWaitableTimer(tm, due, 0, 0, 0, 0);
            var done = false;
            while !done {
                let r = WaitForMultipleObjects(2, hs, 0, 1000);
                if r == 0 { wakes2 += 1; drain(h); }
                else if r == 1 { timer_wakes += 1; done = true; }
                else { done = true; }
            }
        }
        ts2.push(now_ns());
    }
    timeEndPeriod(1);
    print("60 Hz loop (HR timer in wait set): console wakes ", wakes2, " timer wakes ", timer_wakes);
    st_jitter("windows 60 Hz = WaitForMultipleObjects([console, HR waitable timer]) under ConPTY (timeBeginPeriod active)", ts2, period, 1000000);
    print("console failures: ", g_fail);
    print("MARK DONE");
}
