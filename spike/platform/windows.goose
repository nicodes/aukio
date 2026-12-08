// Windows probes without a console: Q5 errno, Q6 random, Q2c 60 Hz timer jitter.
import stats;

extern "kernel32" {
    fn GetLastError() -> u32;
    fn SetLastError(e: u32);
    fn CloseHandle(h: u64) -> i32;
    fn CreateEventW(attrs: u64, manual: i32, initial: i32, name: u64) -> u64;
    fn WaitForSingleObject(h: u64, ms: u32) -> u32;
    fn QueryPerformanceCounter(v: i64&) -> i32;
    fn QueryPerformanceFrequency(v: i64&) -> i32;
    fn CreateWaitableTimerExW(attrs: u64, name: u64, flags: u32, access: u32) -> u64;
    fn SetWaitableTimer(h: u64, due: i64&, period: i32, completion: u64, arg: u64, resume: i32) -> i32;
    fn GetVersion() -> u32;
}
extern "winmm" {
    fn timeBeginPeriod(ms: u32) -> u32;
    fn timeEndPeriod(ms: u32) -> u32;
}
extern "ntdll" {
    fn NtQueryTimerResolution(max: u32&, min: u32&, cur: u32&) -> i32;
}
extern "ws2_32" {
    fn WSAStartup(ver: u16, data: u8[512]&) -> i32;
    fn WSAGetLastError() -> i32;
    fn socket(af: i32, kind: i32, proto: i32) -> u64;
    fn closesocket(s: u64) -> i32;
    fn ioctlsocket(s: u64, cmd: i32, arg: u32&) -> i32;
    fn recv(s: u64, buf: u8[64]&, n: i32, flags: i32) -> i32;
}
extern "bcrypt" {
    fn BCryptGenRandom(alg: u64, buf: u8[1024]&, n: u32, flags: u32) -> i32;
}
extern "bcryptprimitives" {
    fn ProcessPrng(buf: u8[1024]&, n: u64) -> i32;
}

var g_fail: i32 = 0;
var g_freq: i64 = 1;
fn check(name: const u8[:], ok: bool) {
    if ok { print("PASS ", name); } else { print("FAIL ", name); g_fail += 1; }
}

fn now_ns() -> i64 {
    var c: i64 = 0;
    QueryPerformanceCounter(c);
    return (c / g_freq) * 1000000000 + (c % g_freq) * 1000000000 / g_freq;
}

fn q5() {
    print("== Q5 errno (Windows last-error)");
    var rc = WSAStartup(0x0202, wsa_buf);
    check("WSAStartup", rc == 0);
    var g1 = 0; var g2 = 0; var g3 = 0; var g4 = 0; var g5 = 0;
    for i in 1000 {
        let r = closesocket(0xFFFFFFFF);
        let e = WSAGetLastError();
        if r == -1 && e == 10038 { g1 += 1; }
    }
    check("closesocket(bad) -> WSAENOTSOCK(10038) via WSAGetLastError x1000", g1 == 1000);
    for i in 1000 {
        let r = CloseHandle(0x7FFFFF);
        let e = GetLastError();
        if r == 0 && e == 6 { g2 += 1; }
    }
    check("CloseHandle(bad) -> ERROR_INVALID_HANDLE(6) via GetLastError x1000", g2 == 1000);
    // nonblocking recv on a fresh unconnected-then-FIONBIO socket: WSAENOTCONN(10057) path, and EWOULDBLOCK on a connected pair is covered by win_net
    let s = socket(2, 1, 6);
    var one: u32 = 1;
    ioctlsocket(s, -2147195266, one);
    var buf: u8[64] = [0; 64];
    for i in 1000 {
        let n = recv(s, buf, 64, 0);
        let e = WSAGetLastError();
        if n == -1 && e == 10057 { g3 += 1; }
    }
    check("recv on unconnected socket -> WSAENOTCONN(10057) x1000", g3 == 1000);
    for i in 1000 {
        SetLastError(1234 + i as u32);
        let r = closesocket(0xFFFFFFFF);
        var junk: i64[>..] = [];
        for k in 50 { junk.push(k * i); }
        let t = str("x", i, junk.len);
        let e = WSAGetLastError();
        if r == -1 && e == 10038 && t.len > 1 { g4 += 1; }
    }
    check("last-error intact after Goose allocation + string formatting between call and read x1000", g4 == 1000);
    // GetLastError and WSAGetLastError agree
    closesocket(0xFFFFFFFF);
    let a = GetLastError(); let b = WSAGetLastError() as u32;
    print("GetLastError=", a, " WSAGetLastError=", b);
    check("GetLastError == WSAGetLastError", a == b);
    closesocket(s);
}

var wsa_buf: u8[512] = [0; 512];

fn distinct_bytes(a: u8[1024]&, n: i64) -> i64 {
    var seen: u8[256] = [0; 256];
    var d = 0;
    for i in n { if seen[a[i] as i64] == 0 { seen[a[i] as i64] = 1; d += 1; } }
    return d;
}

fn q6() {
    print("== Q6 random: BCryptGenRandom (bcrypt.dll) and ProcessPrng (bcryptprimitives.dll)");
    var a: u8[1024] = [0; 1024];
    var b: u8[1024] = [0; 1024];
    let r1 = BCryptGenRandom(0, a, 64, 2);
    let r2 = BCryptGenRandom(0, b, 64, 2);
    var same = true; var nz = 0;
    for i in 64 { if a[i] != b[i] { same = false; } if a[i] != 0 { nz += 1; } }
    print("BCryptGenRandom status ", r1, " ", r2, " first 8: ", a[0], " ", a[1], " ", a[2], " ", a[3], " ", a[4], " ", a[5], " ", a[6], " ", a[7]);
    check("BCryptGenRandom(NULL, buf, 64, USE_SYSTEM_PREFERRED_RNG) ok, differs, nonzero", r1 == 0 && r2 == 0 && !same && nz > 40);
    var c: u8[1024] = [0; 1024];
    let r3 = BCryptGenRandom(0, c, 1024, 2);
    let d3 = distinct_bytes(c, 1024);
    print("BCryptGenRandom(1024) status ", r3, " distinct ", d3);
    check("BCryptGenRandom 1024 bytes, >200 distinct", r3 == 0 && d3 > 200);
    var p: u8[1024] = [0; 1024];
    var q: u8[1024] = [0; 1024];
    let p1 = ProcessPrng(p, 64);
    let p2 = ProcessPrng(q, 64);
    same = true; nz = 0;
    for i in 64 { if p[i] != q[i] { same = false; } if p[i] != 0 { nz += 1; } }
    print("ProcessPrng ret ", p1, " ", p2, " first 8: ", p[0], " ", p[1], " ", p[2], " ", p[3], " ", p[4], " ", p[5], " ", p[6], " ", p[7]);
    check("ProcessPrng(buf, 64) ok, differs, nonzero", p1 != 0 && p2 != 0 && !same && nz > 40);
    var big: u8[1024] = [0; 1024];
    let p3 = ProcessPrng(big, 1024);
    let d4 = distinct_bytes(big, 1024);
    print("ProcessPrng(1024) ret ", p3, " distinct ", d4);
    check("ProcessPrng 1024 bytes, >200 distinct", p3 != 0 && d4 > 200);
}

fn res_report(label: const u8[:]) {
    var mx: u32 = 0; var mn: u32 = 0; var cur: u32 = 0;
    NtQueryTimerResolution(mx, mn, cur);
    print("timer resolution (100ns units) ", label, ": coarsest=", mx, " finest=", mn, " current=", cur);
}

fn ceil_ms(next: i64) -> u32 {
    let d = next - now_ns();
    if d <= 0 { return 0; }
    return ((d + 999999) / 1000000) as u32;
}

fn loop_wait_ms(label: const u8[:], ev: u64, tol: i64) {
    let period: i64 = 16666667;
    var ts: i64[>..] = [];
    var next = now_ns();
    ts.push(next);
    for k in 600 {
        next += period;
        var t = ceil_ms(next);
        while t > 0 { WaitForSingleObject(ev, t); t = ceil_ms(next); }
        ts.push(now_ns());
    }
    st_jitter(label, ts, period, tol);
}

fn loop_hires(label: const u8[:], tm: u64, tol: i64) {
    let period: i64 = 16666667;
    var ts: i64[>..] = [];
    var next = now_ns();
    ts.push(next);
    for k in 600 {
        next += period;
        let d = next - now_ns();
        if d > 0 {
            var due: i64 = 0 - d / 100;
            SetWaitableTimer(tm, due, 0, 0, 0, 0);
            WaitForSingleObject(tm, 1000);
        }
        ts.push(now_ns());
    }
    st_jitter(label, ts, period, tol);
}

fn loop_spin(label: const u8[:], tol: i64) {
    let period: i64 = 16666667;
    var ts: i64[>..] = [];
    var next = now_ns();
    ts.push(next);
    for k in 600 {
        next += period;
        while now_ns() < next { }
        ts.push(now_ns());
    }
    st_jitter(label, ts, period, tol);
}

fn q2c() {
    print("== Q2c 60 Hz jitter, Windows");
    QueryPerformanceFrequency(g_freq);
    print("QPC frequency ", g_freq, " Hz");
    let ver = GetVersion();
    print("GetVersion major=", ver & 255, " minor=", (ver >> 8) & 255, " build=", ver >> 16);
    let ev = CreateEventW(0, 0, 0, 0);
    res_report("default");
    loop_wait_ms("windows WaitForSingleObject ms-timeout, NO timeBeginPeriod (control)", ev, 1000000);
    let tb = timeBeginPeriod(1);
    print("timeBeginPeriod(1) -> ", tb);
    res_report("after timeBeginPeriod(1)");
    loop_wait_ms("windows WaitForSingleObject ms-timeout + timeBeginPeriod(1)", ev, 1000000);
    let hr = CreateWaitableTimerExW(0, 0, 2, 0x1F0003);
    print("CreateWaitableTimerExW(HIGH_RESOLUTION) handle=", hr, " lasterror=", GetLastError());
    if hr != 0 {
        loop_hires("windows high-resolution waitable timer (+ timeBeginPeriod(1) still active)", hr, 1000000);
        timeEndPeriod(1);
        res_report("after timeEndPeriod(1)");
        loop_hires("windows high-resolution waitable timer, no timeBeginPeriod", hr, 1000000);
        loop_hires("windows high-resolution waitable timer, no timeBeginPeriod (repeat 2)", hr, 1000000);
        loop_hires("windows high-resolution waitable timer, no timeBeginPeriod (repeat 3)", hr, 1000000);
        loop_spin("windows NOISE FLOOR: pure busy-wait on QPC (100% CPU; measures VM scheduling noise only)", 1000000);
    } else { timeEndPeriod(1); }
}

fn main() {
    QueryPerformanceFrequency(g_freq);
    q5();
    q6();
    q2c();
    print("windows failures: ", g_fail);
}
