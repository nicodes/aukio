// Q2b: sockets + console in one wait: auto-reset event + WSAEventSelect, WaitForMultipleObjects([console, ev]), WSAPoll(0).
// Run under ConPTY via conpty_harness.py (peer socket and keystrokes come from the harness on MARK lines).
import stats;

struct SockAddr { family: u16, port_hi: u8, port_lo: u8, a0: u8, a1: u8, a2: u8, a3: u8, zero: u8[8] }
struct PollFd { fd: u64, events: i16, revents: i16, pad 4 }

extern "kernel32" {
    fn GetStdHandle(n: u32) -> u64;
    fn GetConsoleMode(h: u64, mode: u32&) -> i32;
    fn SetConsoleMode(h: u64, mode: u32) -> i32;
    fn CreateEventW(attrs: u64, manual: i32, initial: i32, name: u64) -> u64;
    fn WaitForSingleObject(h: u64, ms: u32) -> u32;
    fn WaitForMultipleObjects(n: u32, hs: u64[2]&, all: i32, ms: u32) -> u32;
    fn GetNumberOfConsoleInputEvents(h: u64, n: u32&) -> i32;
    fn ReadConsoleInputW(h: u64, buf: u8[1280]&, len: u32, nread: u32&) -> i32;
    fn QueryPerformanceCounter(v: i64&) -> i32;
    fn QueryPerformanceFrequency(v: i64&) -> i32;
    fn Sleep(ms: u32);
    fn CreateWaitableTimerExW(attrs: u64, name: u64, flags: u32, access: u32) -> u64;
    fn SetWaitableTimer(h: u64, due: i64&, period: i32, completion: u64, arg: u64, resume: i32) -> i32;
    fn WaitForMultipleObjects3(n: u32, hs: u64[3]&, all: i32, ms: u32) -> u32 = "WaitForMultipleObjects";
}
extern "winmm" {
    fn timeBeginPeriod(ms: u32) -> u32;
    fn timeEndPeriod(ms: u32) -> u32;
}
extern "ws2_32" {
    fn WSAStartup(ver: u16, data: u8[512]&) -> i32;
    fn WSAGetLastError() -> i32;
    fn socket(af: i32, kind: i32, proto: i32) -> u64;
    fn bind(s: u64, a: SockAddr&, len: i32) -> i32;
    fn listen(s: u64, backlog: i32) -> i32;
    fn getsockname(s: u64, a: SockAddr&, len: i32&) -> i32;
    fn connect(s: u64, a: SockAddr&, len: i32) -> i32;
    fn accept(s: u64, a: SockAddr&, len: i32&) -> u64;
    fn send(s: u64, buf: u8[64]&, n: i32, flags: i32) -> i32;
    fn recv(s: u64, buf: u8[64]&, n: i32, flags: i32) -> i32;
    fn closesocket(s: u64) -> i32;
    fn WSAEventSelect(s: u64, ev: u64, events: i32) -> i32;
    fn WSAPoll(fds: PollFd[4]&, n: u32, timeout: i32) -> i32;
}

var g_fail: i32 = 0;
var g_freq: i64 = 1;
var g_h: u64 = 0;       // console input handle
var g_ev: u64 = 0;      // auto-reset socket event
var g_keydown: i64 = 0;
var g_other: i64 = 0;
var g_wsa: u8[512] = [0; 512];

fn check(name: const u8[:], ok: bool) {
    if ok { print("PASS ", name); } else { print("FAIL ", name); g_fail += 1; }
}
fn now_ns() -> i64 {
    var c: i64 = 0;
    QueryPerformanceCounter(c);
    return (c / g_freq) * 1000000000 + (c % g_freq) * 1000000000 / g_freq;
}
fn ms_since(t0: i64) -> i64 { return (now_ns() - t0) / 1000000; }

fn drain_console() -> i64 {
    var total: i64 = 0;
    var buf: u8[1280] = [0; 1280];
    loop {
        var n: u32 = 0;
        GetNumberOfConsoleInputEvents(g_h, n);
        if n == 0 { break; }
        var got: u32 = 0;
        if ReadConsoleInputW(g_h, buf, 64, got) == 0 { break; }
        for i in got as i64 {
            let off = i * 20;
            let t = buf[off] | (buf[off + 1] << 8);
            total += 1;
            if t == 1 && (buf[off + 4] as i64) != 0 { g_keydown += 1; } else { g_other += 1; }
        }
    }
    return total;
}

fn mkaddr(port: i64) -> SockAddr {
    return SockAddr { family: 2, port_hi: (port >> 8) as u8, port_lo: (port & 255) as u8, a0: 127, a1: 0, a2: 0, a3: 1, zero: [0, 0, 0, 0, 0, 0, 0, 0] };
}

// WSAPoll(0) over up to 4 sockets (0 = unused). Returns a bitmask of entries with any revents.
fn poll_mask(s0: u64, s1: u64, s2: u64) -> i64 {
    var z = PollFd { fd: 0, events: 0, revents: 0 };
    var fds: PollFd[4] = [z, z, z, z];
    var n: u32 = 0;
    var idx: i64[4] = [0, 0, 0, 0];
    if s0 != 0 { fds[n as i64] = PollFd { fd: s0, events: 0x100, revents: 0 }; idx[n as i64] = 0; n += 1; }
    if s1 != 0 { fds[n as i64] = PollFd { fd: s1, events: 0x100, revents: 0 }; idx[n as i64] = 1; n += 1; }
    if s2 != 0 { fds[n as i64] = PollFd { fd: s2, events: 0x100, revents: 0 }; idx[n as i64] = 2; n += 1; }
    if n == 0 { return 0; }
    let r = WSAPoll(fds, n, 0);
    if r < 0 { print("WSAPoll error ", WSAGetLastError()); return -1; }
    var mask: i64 = 0;
    for i in n as i64 { if fds[i].revents != 0 { mask = mask | (1 << idx[i]); } }
    return mask;
}

fn wait2(ms: u32) -> u32 {
    var hs: u64[2] = [g_h, g_ev];
    return WaitForMultipleObjects(2, hs, 0, ms);
}

fn send_n(s: u64, n: i32) -> i32 {
    var b: u8[64] = [0x61; 64];
    return send(s, b, n, 0);
}
fn recv_n(s: u64, n: i32) -> i32 {
    var b: u8[64] = [0; 64];
    return recv(s, b, n, 0);
}

// consume stray event signals so the next phase starts clean
fn settle() -> i64 {
    var spurious: i64 = 0;
    while wait2(60) == 1 { spurious += 1; if spurious > 20 { break; } }
    return spurious;
}

fn main() {
    QueryPerformanceFrequency(g_freq);
    g_h = GetStdHandle(4294967286);
    var mode: u32 = 0;
    check("stdin is a console", GetConsoleMode(g_h, mode) != 0);
    SetConsoleMode(g_h, 8);
    drain_console(); g_keydown = 0; g_other = 0;
    check("WSAStartup", WSAStartup(0x0202, g_wsa) == 0);
    g_ev = CreateEventW(0, 0, 0, 0); // auto-reset, initially non-signalled
    print("auto-reset event handle=", g_ev);

    let L = socket(2, 1, 6);
    var a = mkaddr(0);
    check("bind 127.0.0.1:0", bind(L, a, 16) == 0);
    check("listen", listen(L, 8) == 0);
    var alen: i32 = 16;
    var got = mkaddr(0);
    getsockname(L, got, alen);
    let hi: i64 = got.port_hi; let lo: i64 = got.port_lo; let port = hi * 256 + lo;
    // FD_READ|FD_WRITE|FD_ACCEPT|FD_CONNECT|FD_CLOSE
    let evmask: i32 = 1 | 2 | 8 | 16 | 32;
    check("WSAEventSelect(listener, auto-reset ev, FD_READ|FD_ACCEPT|FD_CLOSE|FD_WRITE|FD_CONNECT)", WSAEventSelect(L, g_ev, evmask) == 0);
    // nonblocking proof: accept with nothing pending must return at once with WSAEWOULDBLOCK
    var peer = mkaddr(0); var plen: i32 = 16;
    let t0 = now_ns();
    let pre = accept(L, peer, plen);
    let pe = WSAGetLastError();
    print("accept with nothing pending after WSAEventSelect: ret=", pre, " WSAGetLastError=", pe, " took ", ms_since(t0), " ms (WSAEWOULDBLOCK=10035)");
    check("2b WSAEventSelect makes the socket non-blocking (accept returns WSAEWOULDBLOCK at once)", pre == 0xFFFFFFFFFFFFFFFF && pe == 10035 && ms_since(t0) < 500);
    settle();

    // A: accept wake
    print("MARK net_listening port=", port);
    let ta = now_ns();
    let ra = wait2(15000);
    print("A accept wake: wait returned ", ra, " after ", ms_since(ta), " ms (index 1 = socket event)");
    check("2b wakes for socket (FD_ACCEPT) -> index 1", ra == 1);
    let m = poll_mask(L, 0, 0);
    check("2b WSAPoll(0) harvests listener readable", m == 1);
    var plen2: i32 = 16; var peer2 = mkaddr(0);
    let C = accept(L, peer2, plen2);
    check("accept", C != 0xFFFFFFFFFFFFFFFF);
    WSAEventSelect(C, g_ev, evmask);
    settle();

    // B: data wake
    print("MARK wait_data");
    let tb = now_ns();
    var got_data = false; var spurious_b: i64 = 0;
    loop {
        let r = wait2(10000);
        if r == 258 { break; }
        let mm = poll_mask(0, C, 0);
        if (mm & 2) != 0 { let n = recv_n(C, 64); print("B recv ", n, " bytes"); got_data = n > 0; break; }
        spurious_b += 1;
        if spurious_b > 10 { break; }
    }
    let eb = ms_since(tb);
    print("B data wake after ", eb, " ms, spurious wakes before it: ", spurious_b);
    check("2b wakes for socket data (peer sent after 1 s), by event not timeout", got_data && eb >= 900 && eb < 5000);

    // C: console wake
    print("MARK wait_console");
    let tc = now_ns();
    let rc = wait2(10000);
    print("C wait returned ", rc, " after ", ms_since(tc), " ms (index 0 = console)");
    let nc = drain_console();
    print("  drained ", nc, " console records, keydowns ", g_keydown);
    check("2b wakes for console input -> index 0, key record read", rc == 0 && g_keydown >= 1);
    g_keydown = 0;

    // D: idle, no busy spin
    settle();
    let td = now_ns();
    var iters = 0; var wk = 0; var polls_ready = 0;
    while ms_since(td) < 2000 {
        let pm = poll_mask(L, C, 0);
        if pm != 0 { polls_ready += 1; }
        let r = wait2(100);
        iters += 1;
        if r != 258 { wk += 1; }
    }
    print("D idle 2 s, wait timeout 100 ms: iterations=", iters, " signalled=", wk, " poll_ready=", polls_ready);
    check("2b idle: no busy spin (~20 iterations in 2 s, none signalled)", iters >= 17 && iters <= 21 && wk == 0);
    // idle with long timeout: one iteration
    let te = now_ns();
    let rl = wait2(1500);
    print("D2 idle wait(1500) -> ", rl, " after ", ms_since(te), " ms");
    check("2b idle long wait times out exactly once at ~1.5 s", rl == 258 && ms_since(te) >= 1450 && ms_since(te) < 1700);

    // F: in-process pair for lost-wakeup tests
    let cl = socket(2, 1, 6);
    var dest = mkaddr(port);
    check("connect in-process client", connect(cl, dest, 16) == 0);
    var plen3: i32 = 16; var peer3 = mkaddr(0);
    var S2: u64 = 0xFFFFFFFFFFFFFFFF;
    for k in 50 {
        let r = wait2(100);
        S2 = accept(L, peer3, plen3);
        if S2 != 0xFFFFFFFFFFFFFFFF { break; }
    }
    check("accept in-process connection (after event wake)", S2 != 0xFFFFFFFFFFFFFFFF);
    WSAEventSelect(S2, g_ev, evmask);
    settle();
    var lost = 0; var sp_f = 0; var slow = 0;
    for i in 200 {
        let pm = poll_mask(0, 0, S2);
        if pm != 0 { print("F unexpected readable before send at ", i); recv_n(S2, 64); }
        send_n(cl, 1);               // data arrives between WSAPoll and the wait
        let tw = now_ns();
        var done = false;
        for tries in 6 {
            let r = wait2(2000);
            if r == 258 { lost += 1; break; }
            if (poll_mask(0, 0, S2) & 4) != 0 { recv_n(S2, 64); done = true; break; }
            sp_f += 1;
        }
        if ms_since(tw) > 200 { slow += 1; }
        if !done { break; }
    }
    print("F data between WSAPoll and wait, 200 rounds: lost wakeups=", lost, " spurious wakes=", sp_f, " slow(>200ms)=", slow);
    check("2b no lost wakeup when data arrives between WSAPoll and the wait (200/200)", lost == 0 && slow == 0);

    // G: partial read re-arms FD_READ
    settle();
    send_n(cl, 10);
    var gw = 0;
    var r1 = wait2(2000);
    while r1 == 1 && (poll_mask(0, 0, S2) & 4) == 0 && gw < 5 { gw += 1; r1 = wait2(2000); }
    let n4 = recv_n(S2, 4);
    let tg = now_ns();
    var rg = wait2(1000);
    var gsp = 0;
    while rg == 1 && (poll_mask(0, 0, S2) & 4) == 0 && gsp < 5 { gsp += 1; rg = wait2(1000); }
    print("G partial recv(4) -> ", n4, "; next wait -> ", rg, " after ", ms_since(tg), " ms (index 1 = re-armed with 6 bytes left)");
    check("2b partial recv re-arms FD_READ when data remains", n4 == 4 && rg == 1 && ms_since(tg) < 300);
    recv_n(S2, 64);
    settle();

    // H: control, consumed wake without reading
    send_n(cl, 10);
    var hw = 0;
    var rh = wait2(2000);
    while rh == 1 && (poll_mask(0, 0, S2) & 4) == 0 && hw < 5 { hw += 1; rh = wait2(2000); }
    // event consumed; do not recv. A second wait:
    let th = now_ns();
    let rh2 = wait2(400);
    let still = (poll_mask(0, 0, S2) & 4) != 0;
    print("H control: first wake=", rh, "; second wait without reading -> ", rh2, " (258 = timed out) after ", ms_since(th), " ms; WSAPoll(0) still sees readable=", still);
    check("2b CONTROL confirms rule: WSAPoll(0) must run before every wait (level semantics), event alone is edge-like", rh == 1 && rh2 == 258 && still);
    recv_n(S2, 64);
    settle();

    // I: both console and socket ready at once: neither starves
    print("MARK both");
    Sleep(700);                        // harness types a key meanwhile
    send_n(cl, 3);
    Sleep(50);
    let rb1 = wait2(2000);
    let nb = drain_console();
    let rb2 = wait2(2000);
    let rdy = (poll_mask(0, 0, S2) & 4) != 0;
    print("I both ready: first wait=", rb1, " (0 = console, lowest index), drained ", nb, "; second wait=", rb2, " socket readable=", rdy);
    check("2b console and socket both ready: console first, socket next (no starvation, nothing lost)", rb1 == 0 && rb2 == 1 && rdy);
    recv_n(S2, 64);
    settle();

    // J: peer close from harness
    print("MARK wait_close");
    var closed = false; var rj: u32 = 0;
    let tj = now_ns();
    for k in 6 {
        rj = wait2(10000);
        if rj == 258 { break; }
        if (poll_mask(0, C, 0) & 2) != 0 { let n = recv_n(C, 64); print("J recv after peer close -> ", n); closed = n == 0; break; }
    }
    print("J peer close wake after ", ms_since(tj), " ms");
    check("2b FD_CLOSE wakes and recv returns 0", closed);

    // K: 60 Hz loop with the two-handle wait + ms timeout + timeBeginPeriod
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
            poll_mask(L, C, S2);
            let ms = ((d + 999999) / 1000000) as u32;
            let r = wait2(ms);
            if r != 258 { wakes += 1; drain_console(); }
            d = next - now_ns();
        }
        ts.push(now_ns());
    }
    print("K 60 Hz loop wakes (stragglers): ", wakes);
    st_jitter("windows 60 Hz = WaitForMultipleObjects([console, net_ev], ms) + timeBeginPeriod(1), under ConPTY", ts, period, 1000000);

    // L: console + net event + one-shot HR waitable timer, three handles, WSAPoll(0) each turn
    let tm = CreateWaitableTimerExW(0, 0, 2, 0x1F0003);
    var hs: u64[3] = [g_h, g_ev, tm];
    var ts2: i64[>..] = [];
    var next2 = now_ns();
    ts2.push(next2);
    var cw = 0; var nw = 0; var tw = 0;
    for k in 600 {
        next2 += period;
        var d = next2 - now_ns();
        if d > 0 {
            var due: i64 = 0 - d / 100;
            SetWaitableTimer(tm, due, 0, 0, 0, 0);
            var done = false;
            while !done {
                poll_mask(L, C, S2);
                let r = WaitForMultipleObjects3(3, hs, 0, 1000);
                if r == 0 { cw += 1; drain_console(); }
                else if r == 1 { nw += 1; }
                else { tw += 1; done = true; }
            }
        }
        ts2.push(now_ns());
    }
    timeEndPeriod(1);
    print("L 60 Hz loop wakes: console ", cw, " net ", nw, " timer ", tw);
    st_jitter("windows 60 Hz = WaitForMultipleObjects([console, net_ev, HR waitable timer]) + WSAPoll(0), under ConPTY", ts2, period, 1000000);
    closesocket(cl); closesocket(S2); closesocket(C); closesocket(L);
    print("net failures: ", g_fail);
    print("MARK DONE");
}
