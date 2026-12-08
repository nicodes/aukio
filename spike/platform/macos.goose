// macOS probes: Q5 errno (__error), Q6 getentropy, Q2c jitter via kevent timeout / EVFILT_TIMER.
import stats;

struct Kev { ident: u64, filter: i16, flags: u16, fflags: u32, data: i64, udata: u64 }
struct Timespec { sec: i64, nsec: i64 }

extern "c" {
    fn uname(buf: u8[1600]&) -> i32;
    fn kqueue() -> i32;
    fn kevent_reg(kq: i32, changes: Kev&, nchanges: i32, events: u64, nevents: i32, timeout: u64) -> i32 = "kevent";
    fn kevent_wait(kq: i32, changes: u64, nchanges: i32, events: Kev&, nevents: i32, timeout: Timespec&) -> i32 = "kevent";
    fn socketpair(domain: i32, kind: i32, proto: i32, sv: i32[2]&) -> i32;
    fn recv(fd: i32, buf: u8[64]&, n: u64, flags: i32) -> i64;
    fn read_bad(fd: i32, buf: u8[8]&, n: u64) -> i64 = "read";
    fn close(fd: i32) -> i32;
    fn __error() -> u64;
    fn peek_i32(dst: i32&, src: u64, n: u64) -> u64 = "memcpy";
    fn getentropy(buf: u8[512]&, n: u64) -> i32;
    fn clock_gettime_nsec_np(id: i32) -> u64;
}

var g_fail: i32 = 0;
fn check(name: const u8[:], ok: bool) {
    if ok { print("PASS ", name); } else { print("FAIL ", name); g_fail += 1; }
}

fn errno() -> i32 {
    var e: i32 = -1;
    peek_i32(e, __error(), 4);
    return e;
}

fn cstr(buf: u8[1600]&, off: i64) -> u8[>..] {
    var r: u8[>..] = [];
    var i = off;
    while buf[i] != 0 && i < 1600 { r.push(buf[i]); i += 1; }
    return r;
}

fn now_ns() -> i64 { return clock_gettime_nsec_np(8) as i64; }

fn q5() {
    print("== Q5 errno (macOS __error)");
    var b8: u8[8] = [0; 8];
    var good1 = 0; var good2 = 0; var good3 = 0;
    for i in 1000 {
        let r = read_bad(-1, b8, 8);
        if r == -1 && errno() == 9 { good1 += 1; }
    }
    check("read(-1) -> EBADF(9) x1000", good1 == 1000);
    var sv: i32[2] = [0, 0];
    socketpair(1, 1, 0, sv);
    var buf: u8[64] = [0; 64];
    for i in 1000 {
        let n = recv(sv[0], buf, 64, 0x80); // MSG_DONTWAIT
        if n == -1 && errno() == 35 { good2 += 1; }
    }
    check("recv MSG_DONTWAIT -> EAGAIN(35) x1000", good2 == 1000);
    for i in 1000 {
        let n = recv(sv[0], buf, 64, 0x80);
        var junk: i64[>..] = [];
        for k in 50 { junk.push(k * i); }
        let s = str("x", i, junk.len);
        if n == -1 && errno() == 35 && s.len > 1 { good3 += 1; }
    }
    check("errno intact after Goose allocation + string formatting between call and peek x1000", good3 == 1000);
    close(sv[0]); close(sv[1]);
}

fn q6() {
    print("== Q6 getentropy");
    var a: u8[512] = [0; 512];
    var b: u8[512] = [0; 512];
    let r1 = getentropy(a, 64);
    let r2 = getentropy(b, 64);
    var same = true; var nz = 0;
    for i in 64 { if a[i] != b[i] { same = false; } if a[i] != 0 { nz += 1; } }
    print("getentropy ret ", r1, " ", r2, " first 8 bytes: ", a[0], " ", a[1], " ", a[2], " ", a[3], " ", a[4], " ", a[5], " ", a[6], " ", a[7]);
    check("getentropy(64) ok, differs between calls, not all zero", r1 == 0 && r2 == 0 && !same && nz > 40);
    var c: u8[512] = [0; 512];
    let r256 = getentropy(c, 256);
    var seen: u8[256] = [0; 256];
    var distinct = 0;
    for i in 256 { if seen[c[i] as i64] == 0 { seen[c[i] as i64] = 1; distinct += 1; } }
    print("getentropy(256) ret ", r256, " distinct byte values ", distinct, " (expect ~160)");
    check("getentropy(256) ok (max per call), >120 distinct", r256 == 0 && distinct > 120);
    let r257 = getentropy(c, 257);
    print("getentropy(257) ret ", r257, " errno=", errno(), " (expected failure: n > 256)");
    check("getentropy(257) fails (so callers must chunk to 256)", r257 != 0);
}

fn q2c() {
    print("== Q2c 60 Hz jitter, macOS");
    let period: i64 = 16666667;
    let frames = 600;
    let kq = kqueue();
    var evs = Kev { ident: 0, filter: 0, flags: 0, fflags: 0, data: 0, udata: 0 };
    // (1) kevent timeout toward an absolute schedule, nanosecond resolution
    var ts: i64[>..] = [];
    var next = now_ns();
    ts.push(next);
    for k in frames {
        next += period;
        let d = next - now_ns();
        if d > 0 {
            var t = Timespec { sec: 0, nsec: d };
            kevent_wait(kq, 0, 0, evs, 1, t);
        }
        ts.push(now_ns());
    }
    st_jitter("macos kevent timeout, absolute schedule", ts, period, 1000000);
    // (2) EVFILT_TIMER periodic, NOTE_NSECONDS
    var tm = Kev { ident: 1, filter: -7, flags: 5, fflags: 4, data: period, udata: 0 };
    let rr = kevent_reg(kq, tm, 1, 0, 0, 0);
    print("EVFILT_TIMER register ret=", rr, " errno=", errno());
    var ts2: i64[>..] = [];
    ts2.push(now_ns());
    var missed: i64 = 0;
    for k in frames {
        var t = Timespec { sec: 1, nsec: 0 };
        let n = kevent_wait(kq, 0, 0, evs, 1, t);
        ts2.push(now_ns());
        if n > 0 && evs.data > 1 { missed += evs.data - 1; }
    }
    st_jitter("macos EVFILT_TIMER periodic NOTE_NSECONDS", ts2, period, 1000000);
    print("EVFILT_TIMER missed expirations: ", missed);
    var del = Kev { ident: 1, filter: -7, flags: 2, fflags: 0, data: 0, udata: 0 };
    kevent_reg(kq, del, 1, 0, 0, 0);
    // (3) EVFILT_TIMER with NOTE_CRITICAL (no coalescing) | NOTE_NSECONDS
    var tm3 = Kev { ident: 2, filter: -7, flags: 5, fflags: 36, data: period, udata: 0 };
    kevent_reg(kq, tm3, 1, 0, 0, 0);
    var ts3: i64[>..] = [];
    ts3.push(now_ns());
    var missed3: i64 = 0;
    for k in frames {
        var t = Timespec { sec: 1, nsec: 0 };
        let n = kevent_wait(kq, 0, 0, evs, 1, t);
        ts3.push(now_ns());
        if n > 0 && evs.data > 1 { missed3 += evs.data - 1; }
    }
    st_jitter("macos EVFILT_TIMER NOTE_NSECONDS|NOTE_CRITICAL", ts3, period, 1000000);
    print("EVFILT_TIMER critical missed expirations: ", missed3);
    var del2 = Kev { ident: 2, filter: -7, flags: 2, fflags: 0, data: 0, udata: 0 };
    kevent_reg(kq, del2, 1, 0, 0, 0);
    // (4) hybrid: kevent timeout until 1.5 ms before the deadline, then spin on the clock
    var ts4: i64[>..] = [];
    var next4 = now_ns();
    ts4.push(next4);
    for k in frames {
        next4 += period;
        let d = next4 - now_ns() - 1500000;
        if d > 0 {
            var t = Timespec { sec: 0, nsec: d };
            kevent_wait(kq, 0, 0, evs, 1, t);
        }
        while now_ns() < next4 { }
        ts4.push(now_ns());
    }
    st_jitter("macos hybrid: kevent timeout to deadline-1.5ms then spin (burns ~1.5 ms/frame)", ts4, period, 1000000);
}

fn main() {
    var u: u8[1600] = [0; 1600];
    uname(u);
    print("uname sysname=", cstr(u, 0), " release=", cstr(u, 512), " machine=", cstr(u, 1024));
    q5();
    q6();
    q2c();
    print("macos failures: ", g_fail);
}
