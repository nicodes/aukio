// Q3: one fcntl declaration with padding vs run-time choice by uname().machine. Linux and macOS.
extern "c" {
    fn socket(domain: i32, kind: i32, proto: i32) -> i32;
    fn close(fd: i32) -> i32;
    fn uname(buf: u8[1600]&) -> i32;
    fn fcntl_get(fd: i32, cmd: i32) -> i32 = "fcntl";
    fn fcntl_plain(fd: i32, cmd: i32, arg: i64) -> i32 = "fcntl";
    fn fcntl_pad(fd: i32, cmd: i32, p2: i64, p3: i64, p4: i64, p5: i64, p6: i64, p7: i64, arg: i64) -> i32 = "fcntl";
    fn fcntl_both(fd: i32, cmd: i32, p2: i64, p3: i64, p4: i64, p5: i64, p6: i64, p7: i64, arg: i64) -> i32 = "fcntl";
}

var g_fail: i32 = 0;
fn check(name: const u8[:], ok: bool) {
    if ok { print("PASS ", name); } else { print("FAIL ", name); g_fail += 1; }
}

fn cstr(buf: u8[1600]&, off: i64) -> u8[>..] {
    var r: u8[>..] = [];
    var i = off;
    while buf[i] != 0 && i < 1600 { r.push(buf[i]); i += 1; }
    return r;
}

fn main() {
    var u: u8[1600] = [0; 1600];
    uname(u);
    let sys = cstr(u, 0);
    let is_mac = sys.len > 0 && sys[0] == 68; // 'D'arwin
    let machine = cstr(u, if is_mac { 1024 } else { 260 });
    print("uname sysname=", sys, " machine=", machine, " is_mac=", is_mac);
    let nb: i32 = if is_mac { 4 } else { 2048 };
    let arm_apple = is_mac && machine.len > 0 && machine[0] == 97; // "arm64"

    // A: single declaration passing the flag in both places (fresh sockets, 1000x)
    var okA = 0; var badA = 0; var lastA = 0;
    for i in 1000 {
        let s = socket(2, 1, 0);
        let fl = fcntl_get(s, 3);
        fcntl_both(s, 4, (fl | nb), 0, 0, 0, 0, 0, (fl | nb));
        let after = fcntl_get(s, 3);
        if (after & nb) != 0 && after == (fl | nb) { okA += 1; } else { badA += 1; lastA = after; }
        close(s);
    }
    print("fcntl_both F_SETFL O_NONBLOCK: ok=", okA, " bad=", badA, " lastbad_flags=", lastA);
    check("fcntl_both F_SETFL x1000", okA == 1000);

    // A2: F_SETFD FD_CLOEXEC through fcntl_both, 1000x
    var okC = 0;
    for i in 1000 {
        let s = socket(2, 1, 0);
        let c0 = fcntl_get(s, 1);
        fcntl_both(s, 2, 1, 0, 0, 0, 0, 0, 1);
        let c1 = fcntl_get(s, 1);
        if (c1 & 1) != 0 && (c0 & 1) == 0 { okC += 1; }
        close(s);
    }
    check("fcntl_both F_SETFD FD_CLOEXEC x1000", okC == 1000);

    // A3: fcntl_both after stack pollution by an unrelated call with many args (robustness)
    var okJ = 0;
    for i in 1000 {
        let s = socket(2, 1, 0);
        let fl = fcntl_get(s, 3);
        fcntl_pad(s, 3, 7, 7, 7, 7, 7, 7, 0x7777);
        fcntl_both(s, 4, (fl | nb), 0, 0, 0, 0, 0, (fl | nb));
        if (fcntl_get(s, 3) & nb) != 0 { okJ += 1; }
        close(s);
    }
    check("fcntl_both F_SETFL after stack junk x1000", okJ == 1000);

    // B: run-time choice: padded on Apple arm64, plain elsewhere
    var okB = 0;
    for i in 1000 {
        let s = socket(2, 1, 0);
        let fl = fcntl_get(s, 3);
        if arm_apple { fcntl_pad(s, 4, 0, 0, 0, 0, 0, 0, (fl | nb)); }
        else { fcntl_plain(s, 4, (fl | nb)); }
        if (fcntl_get(s, 3) & nb) != 0 { okB += 1; }
        close(s);
    }
    print("runtime choice via uname machine: apple_arm64=", arm_apple, " ok=", okB);
    check("runtime-chosen fcntl (padded on Apple arm64, plain otherwise) x1000", okB == 1000);

    // Negative controls (informational): the wrong declaration for this machine
    var okW = 0;
    for i in 100 {
        let s = socket(2, 1, 0);
        let fl = fcntl_get(s, 3);
        if arm_apple { fcntl_plain(s, 4, (fl | nb)); } else { fcntl_pad(s, 4, 0, 0, 0, 0, 0, 0, (fl | nb)); }
        if (fcntl_get(s, 3) & nb) != 0 { okW += 1; }
        close(s);
    }
    print("INFO control wrong-declaration success ", okW, "/100 (arm64 expected: plain fails; x64 pad fails on macOS)");
    print("fcntl failures: ", g_fail);
}
