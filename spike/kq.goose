// macOS probe 4: kqueue EVFILT_READ on a tty/pty (fd 0, /dev/tty) plus a socketpair control.
struct Kev { ident: u64, filter: i16, flags: u16, fflags: u32, data: i64, udata: u64 }
struct Timespec { sec: i64, nsec: i64 }

extern "c" {
    fn kqueue() -> i32;
    fn kevent_reg(kq: i32, changes: Kev&, nchanges: i32, events: u64, nevents: i32, timeout: u64) -> i32 = "kevent";
    fn kevent_wait(kq: i32, changes: u64, nchanges: i32, events: Kev&, nevents: i32, timeout: Timespec&) -> i32 = "kevent";
    fn isatty(fd: i32) -> i32;
    fn socketpair(domain: i32, kind: i32, proto: i32, sv: i32[2]&) -> i32;
    fn write(fd: i32, buf: u8[4]&, n: u64) -> i64;
    fn open_p(path: u8[16]&, flags: i32) -> i32 = "open";
    fn close(fd: i32) -> i32;
    fn __error() -> u64;
    fn peek_i32(dst: i32&, src: u64, n: u64) -> u64 = "memcpy";
}

fn errno() -> i32 {
    var e: i32 = -1;
    peek_i32(e, __error(), 4);
    return e;
}

fn reg(kq: i32, label: const u8[:], fd: i32) -> bool {
    var ch = Kev { ident: fd as u64, filter: -1, flags: 0x21, fflags: 0, data: 0, udata: fd as u64 };
    let r = kevent_reg(kq, ch, 1, 0, 0, 0);
    let e = errno();
    if r == 0 {
        print("PASS kevent register EVFILT_READ ", label, " fd=", fd);
        return true;
    }
    print("FAIL kevent register EVFILT_READ ", label, " fd=", fd, " ret=", r, " errno=", e);
    return false;
}

fn main() {
    print("isatty(0)=", isatty(0), " isatty(1)=", isatty(1), " isatty(2)=", isatty(2));
    let kq = kqueue();
    print("kqueue fd=", kq);
    let ok0 = reg(kq, "stdin", 0);

    var path: u8[16] = [0; 16];
    let src = "/dev/tty";
    for i in 8 { path[i] = src[i]; }
    let tfd = open_p(path, 4);
    print("open(/dev/tty, O_RDONLY|O_NONBLOCK) = ", tfd, " errno=", errno());
    var ok_tty = false;
    if tfd >= 0 { ok_tty = reg(kq, "/dev/tty", tfd); } else { print("SKIP /dev/tty not reachable"); }

    var sv: i32[2] = [0, 0];
    socketpair(1, 1, 0, sv);
    let ok_sp = reg(kq, "socketpair control", sv[0]);
    var b: u8[4] = [65, 0, 0, 0];
    write(sv[1], b, 1);

    // wait up to 4 s total for events; stdin data is written by the outer shell after ~1 s
    var seen0 = false;
    var seen_tty = false;
    var seen_sp = false;
    var evs = Kev { ident: 0, filter: 0, flags: 0, fflags: 0, data: 0, udata: 0 };
    for round in 8 {
        var ts = Timespec { sec: 0, nsec: 500000000 };
        let n = kevent_wait(kq, 0, 0, evs, 1, ts);
        if n > 0 {
            print("event: ident=", evs.ident, " filter=", evs.filter, " flags=", evs.flags, " data=", evs.data);
            if evs.ident == 0 { seen0 = true; }
            if tfd >= 0 && evs.ident == tfd as u64 { seen_tty = true; }
            if evs.ident == sv[0] as u64 { seen_sp = true; }
            // level-ish drain: remove readers already seen so the others report
            var del = Kev { ident: evs.ident, filter: -1, flags: 2, fflags: 0, data: 0, udata: 0 };
            kevent_reg(kq, del, 1, 0, 0, 0);
        } else if n < 0 {
            print("kevent wait error ret=", n, " errno=", errno());
        }
    }
    if ok0 { print(if seen0 { "PASS" } else { "FAIL" }, " stdin reported readable after a byte was typed: ", seen0); }
    if ok_tty { print(if seen_tty { "PASS" } else { "FAIL" }, " /dev/tty reported readable: ", seen_tty); }
    if ok_sp { print(if seen_sp { "PASS" } else { "FAIL" }, " socketpair control reported readable: ", seen_sp); }
}
