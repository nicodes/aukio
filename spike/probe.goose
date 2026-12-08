// macOS probes 1, 2, 3, 5: fcntl routes, errno, accepted-socket flags, SO_NOSIGPIPE.
struct SockAddr { len: u8, family: u8, port_hi: u8, port_lo: u8, a0: u8, a1: u8, a2: u8, a3: u8, zero: u8[8] }

extern "c" {
    fn socket(domain: i32, kind: i32, proto: i32) -> i32;
    fn socketpair(domain: i32, kind: i32, proto: i32, sv: i32[2]&) -> i32;
    fn close(fd: i32) -> i32;
    fn usleep(us: u32) -> i32;
    fn fcntl_get(fd: i32, cmd: i32) -> i32 = "fcntl";
    fn fcntl_plain(fd: i32, cmd: i32, arg: i64) -> i32 = "fcntl";
    fn fcntl_pad(fd: i32, cmd: i32, p2: i64, p3: i64, p4: i64, p5: i64, p6: i64, p7: i64, arg: i64) -> i32 = "fcntl";
    fn recv(fd: i32, buf: u8[64]&, n: u64, flags: i32) -> i64;
    fn __error() -> u64;
    fn peek_i32(dst: i32&, src: u64, n: u64) -> u64 = "memcpy";
    fn bind(fd: i32, addr: SockAddr&, len: u32) -> i32;
    fn listen(fd: i32, backlog: i32) -> i32;
    fn getsockname(fd: i32, addr: SockAddr&, len: u32&) -> i32;
    fn connect(fd: i32, addr: SockAddr&, len: u32) -> i32;
    fn accept(fd: i32, addr: SockAddr&, len: u32&) -> i32;
    fn setsockopt(fd: i32, level: i32, name: i32, val: i32&, len: u32) -> i32;
    fn getsockopt(fd: i32, level: i32, name: i32, val: i32&, len: u32&) -> i32;
}

fn check(name: const u8[:], ok: bool) {
    if ok { print("PASS ", name); } else { print("FAIL ", name); }
}

fn errno() -> i32 {
    var e: i32 = -1;
    peek_i32(e, __error(), 4);
    return e;
}

// 0 = none works, 1 = plain 3-arg binding, 2 = padded binding
var mode: i32 = 0;

fn set_flags(fd: i32, flags: i32, via: i32) -> i32 {
    if via == 1 { return fcntl_plain(fd, 4, flags); }
    return fcntl_pad(fd, 4, 0, 0, 0, 0, 0, 0, flags);
}

fn set_nonblock(fd: i32) -> bool {
    if mode == 0 { return false; }
    let fl = fcntl_get(fd, 3);
    set_flags(fd, fl | 4, mode);
    return (fcntl_get(fd, 3) & 4) != 0;
}

fn select_mode() {
    let s = socket(2, 1, 0);
    let b = fcntl_get(s, 3);
    fcntl_pad(s, 4, 0, 0, 0, 0, 0, 0, b | 4);
    if (fcntl_get(s, 3) & 4) != 0 { mode = 2; }
    close(s);
    if mode == 0 {
        let s2 = socket(2, 1, 0);
        fcntl_plain(s2, 4, b | 4);
        if (fcntl_get(s2, 3) & 4) != 0 { mode = 1; }
        close(s2);
    }
    print("selected mode (1 plain, 2 padded, 0 none): ", mode);
}

fn probe1() {
    print("== probe1: fcntl routes");
    // route 1: padded binding
    var s = socket(2, 1, 0);
    let before = fcntl_get(s, 3);
    let r = set_flags(s, before | 4, 2);
    let after = fcntl_get(s, 3);
    print("padded: F_GETFL before=", before, " F_SETFL ret=", r, " after=", after, " errno=", errno());
    let pad_ok = (after & 4) != 0;
    check("fcntl padded F_SETFL O_NONBLOCK", pad_ok);
    close(s);
    // plain 3-arg binding on a fresh socket
    s = socket(2, 1, 0);
    let b2 = fcntl_get(s, 3);
    let r2 = set_flags(s, b2 | 4, 1);
    let a2 = fcntl_get(s, 3);
    print("plain: F_GETFL before=", b2, " F_SETFL ret=", r2, " after=", a2, " errno=", errno());
    let plain_ok = (a2 & 4) != 0;
    check("fcntl plain 3-arg F_SETFL O_NONBLOCK", plain_ok);
    close(s);
    // FD_CLOEXEC via F_SETFD(2)/F_GETFD(1), both bindings, each on a fresh socket
    s = socket(2, 1, 0);
    let c0 = fcntl_get(s, 1);
    let rp = fcntl_pad(s, 2, 0, 0, 0, 0, 0, 0, 1);
    let cp = fcntl_get(s, 1);
    print("padded F_GETFD before=", c0, " F_SETFD ret=", rp, " after=", cp);
    check("FD_CLOEXEC via padded F_SETFD", (cp & 1) != 0 && (c0 & 1) == 0);
    close(s);
    s = socket(2, 1, 0);
    let rq = fcntl_plain(s, 2, 1);
    let cq = fcntl_get(s, 1);
    print("plain  F_SETFD ret=", rq, " after=", cq);
    check("FD_CLOEXEC via plain F_SETFD", (cq & 1) != 0);
    close(s);
    // plain F_SETFL after polluting the stack slot with junk (fcntl_pad ignores args for F_GETFL)
    s = socket(2, 1, 0);
    let fl = fcntl_get(s, 3);
    fcntl_pad(s, 3, 7, 7, 7, 7, 7, 7, 0x7777);
    let rj = fcntl_plain(s, 4, fl | 4);
    let aj = fcntl_get(s, 3);
    print("plain F_SETFL after stack junk: ret=", rj, " before=", fl, " after=", aj);
    check("fcntl plain F_SETFL after stack junk", aj == (fl | 4));
    close(s);
}

fn probe2() {
    print("== probe2: nonblocking recv errno");
    var sv: i32[2] = [0, 0];
    let rc = socketpair(1, 1, 0, sv);
    print("socketpair rc=", rc, " fds=", sv[0], ",", sv[1]);
    check("socketpair", rc == 0);
    check("set_nonblock(sv[0])", set_nonblock(sv[0]));
    var buf: u8[64] = [0; 64];
    var good = 0;
    var last = 0;
    for i in 1000 {
        let n = recv(sv[0], buf, 64, 0);
        let e = errno();
        last = e;
        if n == -1 && e == 35 { good += 1; }
    }
    print("recv on idle nonblocking connected socket: EAGAIN count ", good, "/1000 last errno=", last);
    check("recv -> -1/EAGAIN(35), errno intact", good == 1000);
    // unconnected, blocking socket: ENOTCONN expected (57)
    let u = socket(2, 1, 0);
    let n2 = recv(u, buf, 64, 0);
    print("recv on unconnected TCP socket: ret=", n2, " errno=", errno(), " (macOS ENOTCONN=57)");
    close(u);
    // ffi::bytes alternative not needed if memcpy binding works
}

fn mkaddr(port: i64) -> SockAddr {
    return SockAddr { len: 16, family: 2, port_hi: (port >> 8) as u8, port_lo: (port & 255) as u8, a0: 127, a1: 0, a2: 0, a3: 1, zero: [0, 0, 0, 0, 0, 0, 0, 0] };
}

fn probe3() {
    print("== probe3: accepted socket inherits O_NONBLOCK?");
    let ls = socket(2, 1, 0);
    var a = mkaddr(0);
    check("bind 127.0.0.1:0", bind(ls, a, 16) == 0);
    check("listen", listen(ls, 4) == 0);
    var alen: u32 = 16;
    var got = mkaddr(0);
    check("getsockname", getsockname(ls, got, alen) == 0);
    let hi: i64 = got.port_hi; let lo: i64 = got.port_lo; let port = hi * 256 + lo;
    print("listener port ", port, " sin_len=", got.len, " family=", got.family, " alen=", alen);
    check("set_nonblock(listener)", set_nonblock(ls));
    var peer = mkaddr(0);
    var plen: u32 = 16;
    let pre = accept(ls, peer, plen);
    print("accept with nothing pending: ret=", pre, " errno=", errno(), " (EAGAIN=35)");
    check("nonblocking accept -> -1/EAGAIN", pre == -1 && errno() == 35);
    let cs = socket(2, 1, 0);
    var dest = mkaddr(port);
    let cr = connect(cs, dest, 16);
    print("connect (blocking client) ret=", cr);
    check("connect", cr == 0);
    var ps = mkaddr(0);
    var pl: u32 = 16;
    var ac = accept(ls, ps, pl);
    var tries = 0;
    while ac < 0 && tries < 100 { usleep(10000); tries += 1; ac = accept(ls, ps, pl); }
    print("accept needed ", tries, " retries (10 ms each)");
    print("accept ret=", ac, " errno=", errno());
    check("accept", ac >= 0);
    let lfl = fcntl_get(ls, 3);
    let afl = fcntl_get(ac, 3);
    let cfl = fcntl_get(cs, 3);
    print("F_GETFL listener=", lfl, " accepted=", afl, " client=", cfl);
    print("accepted O_NONBLOCK inherited: ", (afl & 4) != 0);
    check("accepted socket F_GETFL readable", afl >= 0);
    // behavior check: recv on accepted idle socket
    var buf: u8[64] = [0; 64];
    let n = recv(ac, buf, 64, 0);
    print("recv on accepted idle socket returned immediately: ret=", n, " errno=", errno());
    close(ac); close(cs); close(ls);
}

fn probe5() {
    print("== probe5: SO_NOSIGPIPE");
    let s = socket(2, 1, 0);
    var on: i32 = 1;
    let r = setsockopt(s, 0xffff, 0x1022, on, 4);
    var v: i32 = -1;
    var l: u32 = 4;
    let g = getsockopt(s, 0xffff, 0x1022, v, l);
    print("setsockopt ret=", r, " errno=", errno(), " getsockopt ret=", g, " value=", v);
    check("SO_NOSIGPIPE setsockopt", r == 0);
    check("SO_NOSIGPIPE reads back", g == 0 && v != 0);
    close(s);
}

fn main() {
    select_mode();
    probe2();
    probe3();
    probe5();
    probe1();
}
