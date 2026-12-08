// Linux probes: Q4 epoll_event layout, Q5 errno, Q6 getrandom, Q2c jitter via timerfd / epoll_wait timeout.
import stats;

struct Itimerspec { isec: i64, insec: i64, vsec: i64, vnsec: i64 }

extern "c" {
    fn uname(buf: u8[1600]&) -> i32;
    fn epoll_create1(flags: i32) -> i32;
    fn epoll_ctl(ep: i32, op: i32, fd: i32, ev: u8[16]&) -> i32;
    fn epoll_ctl_null(ep: i32, op: i32, fd: i32, ev: u64) -> i32 = "epoll_ctl";
    fn epoll_wait(ep: i32, buf: u8[256]&, maxev: i32, timeout: i32) -> i32;
    fn eventfd(init: u32, flags: i32) -> i32;
    fn write(fd: i32, buf: u8[8]&, n: u64) -> i64;
    fn read(fd: i32, buf: u8[8]&, n: u64) -> i64;
    fn read_bad(fd: i32, buf: u8[8]&, n: u64) -> i64 = "read";
    fn close(fd: i32) -> i32;
    fn socketpair(domain: i32, kind: i32, proto: i32, sv: i32[2]&) -> i32;
    fn recv(fd: i32, buf: u8[64]&, n: u64, flags: i32) -> i64;
    fn __errno_location() -> u64;
    fn peek_i32(dst: i32&, src: u64, n: u64) -> u64 = "memcpy";
    fn getrandom(buf: u8[1024]&, n: u64, flags: u32) -> i64;
    fn clock_gettime(id: i32, ts: i64[2]&) -> i32;
    fn timerfd_create(clock: i32, flags: i32) -> i32;
    fn timerfd_settime(fd: i32, flags: i32, new_value: Itimerspec&, old: u64) -> i32;
}

var g_fail: i32 = 0;
fn check(name: const u8[:], ok: bool) {
    if ok { print("PASS ", name); } else { print("FAIL ", name); g_fail += 1; }
}

fn errno() -> i32 {
    var e: i32 = -1;
    peek_i32(e, __errno_location(), 4);
    return e;
}

fn cstr(buf: u8[1600]&, off: i64) -> u8[>..] {
    var r: u8[>..] = [];
    var i = off;
    while buf[i] != 0 && i < 1600 { r.push(buf[i]); i += 1; }
    return r;
}

fn now_ns() -> i64 {
    var ts: i64[2] = [0, 0];
    clock_gettime(1, ts);
    return ts[0] * 1000000000 + ts[1];
}

fn put32(b: u8[16]&, off: i64, v: u32) { for i in 4 { b[off + i] = ((v >> (8 * i)) & 255) as! u8; } }
fn put64(b: u8[16]&, off: i64, v: u64) { for i in 8 { b[off + i] = ((v >> (8 * i)) & 255) as! u8; } }
fn get32(b: u8[256]&, off: i64) -> u32 { var v: u32 = 0; for i in 4 { v = v | ((b[off + i] as u32) << (8 * i)); } return v; }
fn get64(b: u8[256]&, off: i64) -> u64 { var v: u64 = 0; for i in 8 { v = v | ((b[off + i] as u64) << (8 * i)); } return v; }

fn token(i: i64) -> u64 { return ((0xC0DE0000 + i) as u64) * 4294967296 + (0x1234500 + i) as u64; }

fn q4(is_arm: bool) {
    print("== Q4 epoll_event layout, aarch64=", is_arm);
    let rec: i64 = if is_arm { 16 } else { 12 };
    let doff: i64 = if is_arm { 8 } else { 4 };
    let ep = epoll_create1(0x80000);
    check("epoll_create1", ep >= 0);
    var fds: i32[>..] = [];
    for i in 6 {
        let fd = eventfd(0, 0x80000);
        var ev: u8[16] = [0; 16];
        put32(ev, 0, 1); // EPOLLIN
        put64(ev, doff, token(i));
        let r = epoll_ctl(ep, 1, fd, ev);
        if r != 0 { print("epoll_ctl ADD failed errno=", errno()); }
        fds.push(fd);
    }
    var one: u8[8] = [1, 0, 0, 0, 0, 0, 0, 0];
    // make events 1,3,4 ready
    write(fds[1], one, 8); write(fds[3], one, 8); write(fds[4], one, 8);
    var buf: u8[256] = [0; 256];
    let n = epoll_wait(ep, buf, 16, 1000);
    print("epoll_wait returned ", n, " (expect 3)");
    var seen: i64 = 0;
    var wrong_seen: i64 = 0;
    for k in n {
        let ev = get32(buf, k * rec);
        let tok = get64(buf, k * rec + doff);
        var idx: i64 = -1;
        for i in 6 { if tok == token(i) { idx = i; } }
        print("  rec ", k, ": events=", ev, " token=", tok, " -> source ", idx);
        if idx == 1 || idx == 3 || idx == 4 { seen += 1; }
        // negative control: decode at the other layout
        let orec: i64 = if is_arm { 12 } else { 16 };
        let odoff: i64 = if is_arm { 4 } else { 8 };
        let otok = get64(buf, k * orec + odoff);
        for i in 6 { if otok == token(i) { wrong_seen += 1; } }
    }
    check("epoll tokens round-trip for 3 ready events (runtime-selected layout)", n == 3 && seen == 3);
    print("INFO other-layout decode matched ", wrong_seen, " tokens (record 0 matches by chance when offsets coincide)");
    // read-back of the event mask for a 16-byte struct: EPOLL_CTL_DEL with NULL
    let r = epoll_ctl_null(ep, 2, fds[1], 0);
    check("EPOLL_CTL_DEL with NULL event (second binding)", r == 0);
    var rb: u8[8] = [0; 8];
    read(fds[1], rb, 8);
    var rb3: u8[8] = [0; 8];
    read(fds[3], rb3, 8); read(fds[4], rb3, 8);
    let n2 = epoll_wait(ep, buf, 16, 50);
    check("after DEL and draining, epoll_wait returns 0", n2 == 0);
    // all events at once, count and decode 6 records
    for i in 6 { if i != 1 { write(fds[i], one, 8); } }
    let n3 = epoll_wait(ep, buf, 16, 1000);
    var mask: i64 = 0;
    for k in n3 {
        let tok = get64(buf, k * rec + doff);
        for i in 6 { if tok == token(i) { mask = mask | (1 << i); } }
    }
    print("epoll_wait returned ", n3, " records, source mask=", mask, " (expect 5 records, mask 61)");
    check("epoll: 5 events decode to 5 distinct tokens", n3 == 5 && mask == 61);
    for fd in fds { close(fd); }
    close(ep);
}

fn q5() {
    print("== Q5 errno");
    var b8: u8[8] = [0; 8];
    var good1 = 0; var good2 = 0; var good3 = 0; var good4 = 0; var good5 = 0;
    for i in 1000 {
        let r = read_bad(-1, b8, 8);
        let e = errno();
        if r == -1 && e == 9 { good1 += 1; }
    }
    check("read(-1) -> EBADF(9) x1000, immediate peek", good1 == 1000);
    var sv: i32[2] = [0, 0];
    socketpair(1, 1 | 2048, 0, sv); // AF_UNIX, SOCK_STREAM|SOCK_NONBLOCK
    var buf: u8[64] = [0; 64];
    for i in 1000 {
        let n = recv(sv[0], buf, 64, 0);
        let e = errno();
        if n == -1 && e == 11 { good2 += 1; }
    }
    check("nonblocking recv -> EAGAIN(11) x1000", good2 == 1000);
    // intervening Goose work between the failing call and the read of errno
    for i in 1000 {
        let n = recv(sv[0], buf, 64, 0);
        var junk: i64[>..] = [];
        for k in 50 { junk.push(k * i); }
        let s = str("x", i, junk.len);
        let e = errno();
        if n == -1 && e == 11 && s.len > 1 { good3 += 1; }
    }
    check("errno intact after Goose allocation + string formatting between call and peek x1000", good3 == 1000);
    // errno read after print() (which does I/O) -- informational
    for i in 10 {
        let n = recv(sv[0], buf, 64, 0);
        print_quiet(i);
        let e = errno();
        if n == -1 && e == 11 { good4 += 1; }
    }
    print("INFO errno survives a print() in between: ", good4, "/10");
    // ENOENT via epoll_ctl DEL on unregistered fd
    let ep = epoll_create1(0);
    for i in 1000 {
        let r = epoll_ctl_null(ep, 2, sv[1], 0);
        let e = errno();
        if r == -1 && e == 2 { good5 += 1; }
    }
    check("epoll_ctl DEL unregistered -> ENOENT(2) x1000", good5 == 1000);
    close(ep); close(sv[0]); close(sv[1]);
}

fn print_quiet(i: i64) { if i == -1 { print("never"); } else { print("(print between call and errno peek)"); } }

fn q6() {
    print("== Q6 getrandom");
    var a: u8[1024] = [0; 1024];
    var b: u8[1024] = [0; 1024];
    let n1 = getrandom(a, 64, 0);
    let n2 = getrandom(b, 64, 0);
    print("getrandom ret ", n1, " ", n2);
    var same = true; var nz = 0;
    for i in 64 { if a[i] != b[i] { same = false; } if a[i] != 0 { nz += 1; } }
    print("first 8 bytes of call 1: ", a[0], " ", a[1], " ", a[2], " ", a[3], " ", a[4], " ", a[5], " ", a[6], " ", a[7]);
    check("getrandom(64) returns 64 bytes, differs between calls, not all zero", n1 == 64 && n2 == 64 && !same && nz > 40);
    let n3 = getrandom(a, 1024, 0);
    var seen: u8[256] = [0; 256];
    var distinct = 0;
    for i in 1024 { if seen[a[i] as i64] == 0 { seen[a[i] as i64] = 1; distinct += 1; } }
    print("getrandom(1024) ret ", n3, " distinct byte values ", distinct, " (expect ~250)");
    check("getrandom(1024) ret 1024, >200 distinct values", n3 == 1024 && distinct > 200);
}

fn wait_period_ms(next: i64) -> i32 {
    let d = next - now_ns();
    if d <= 0 { return 0; }
    return ((d + 999999) / 1000000) as i32;
}

fn q2c() {
    print("== Q2c 60 Hz jitter, Linux");
    let period: i64 = 16666667;
    let frames = 600;
    var buf: u8[256] = [0; 256];
    // (1) epoll_wait with ms timeout toward an absolute schedule
    let ep = epoll_create1(0);
    var ts: i64[>..] = [];
    var next = now_ns();
    ts.push(next);
    for k in frames {
        next += period;
        var t = wait_period_ms(next);
        while t > 0 { epoll_wait(ep, buf, 16, t); t = wait_period_ms(next); }
        ts.push(now_ns());
    }
    st_jitter("linux epoll_wait ms-timeout, absolute schedule", ts, period, 1000000);
    // (2) timerfd periodic, waited via epoll
    let tfd = timerfd_create(1, 0x80800); // CLOCK_MONOTONIC, TFD_NONBLOCK|TFD_CLOEXEC
    var ev: u8[16] = [0; 16];
    put32(ev, 0, 1);
    epoll_ctl(ep, 1, tfd, ev);
    var its = Itimerspec { isec: 0, insec: period, vsec: 0, vnsec: period };
    timerfd_settime(tfd, 0, its, 0);
    var ts2: i64[>..] = [];
    ts2.push(now_ns());
    var rb: u8[8] = [0; 8];
    var missed: i64 = 0;
    for k in frames {
        epoll_wait(ep, buf, 16, 1000);
        ts2.push(now_ns());
        read(tfd, rb, 8);
        let ticks = rb[0] as i64;
        if ticks > 1 { missed += ticks - 1; }
    }
    st_jitter("linux timerfd periodic via epoll_wait", ts2, period, 1000000);
    print("timerfd missed ticks: ", missed);
}

fn main() {
    var u: u8[1600] = [0; 1600];
    uname(u);
    let sys = cstr(u, 0); let rel = cstr(u, 130); let machine = cstr(u, 260);
    print("uname sysname=", sys, " release=", rel, " machine=", machine);
    let is_arm = machine.len > 0 && machine[0] == 97; // "aarch64"
    q4(is_arm);
    q5();
    q6();
    q2c();
    print("linux failures: ", g_fail);
}
