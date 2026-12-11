// Real TCP on Linux and macOS: an echo server and concurrent clients over loopback, half-close, large transfers through
// small socket buffers, refused connects, resets, descriptor exhaustion, cancellation, graceful shutdown, IPv6 and
// the address functions. The same program runs on both Goose backends. Lines that start with "note" are informational
// and may differ between machines.
import aukio from "../..";
import platform.aukio;

struct Rlimit { cur: u64, max: u64 }
extern "tc" {
    fn getrlimit(resource: i32, lim: Rlimit&) -> i32;
    fn setrlimit(resource: i32, lim: Rlimit&) -> i32;
    fn dup(fd: i32) -> i32;
    fn close(fd: i32) -> i32;
}

let CLIENTS: i64 = 6;
let PAYLOAD: i64 = 300000;
let CHUNK:   i64 = 4096;

// One buffer per role and connection: every slice a frame holds comes from the same global (draft 41).
var bufs:         u8[262144] = [0; 262144];
var accepted:     i64        = 0;
var served_bytes: i64        = 0;

fn server_buf(id: i64) -> u8[:] { return bufs[id * CHUNK..(id + 1) * CHUNK]; }
fn writer_buf(id: i64) -> u8[:] { return bufs[(16 + id) * CHUNK..(17 + id) * CHUNK]; }
fn reader_buf(id: i64) -> u8[:] { return bufs[(32 + id) * CHUNK..(33 + id) * CHUNK]; }
fn scratch() -> u8[:] { return bufs[48 * CHUNK..49 * CHUNK]; }

// The byte at `pos` of connection `id`'s stream.
fn pattern(id: i64, pos: i64) -> u8 { return ((pos * 7 + id * 13 + (pos >> 8)) & 255) as! u8; }

fn fill(id: i64, pos: i64, n: i64) {
    let b = writer_buf(id);
    for k in n { b[k] = pattern(id, pos + k); }
}

fn verify(id: i64, pos: i64, n: i64) -> bool {
    let b = reader_buf(id);
    for k in n { if b[k] != pattern(id, pos + k) { return false; } }
    return true;
}

coro fn echo_conn(s: aukio::TcpStream, id: i64) -> i64 yield aukio::Waits resume aukio::Event {
    var stream = s;
    var total = 0;
    loop {
        let r = aukio::read(stream, server_buf(id));
        guard r.err == aukio::Err.Ok && r.n > 0 else { break; }
        let w = aukio::write_all(stream, server_buf(id)[..r.n]);
        guard w.err == aukio::Err.Ok else { break; }
        total += r.n;
    }
    aukio::close(stream);
    served_bytes += total;
    return total;
}

// Accepts `count` connections and starts an echo task for each.
coro fn acceptor(l: aukio::TcpListener, count: i64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    var n = 0;
    while n < count {
        let a = aukio::accept(l);
        if a.err == aukio::Err.Again { continue; }
        if a.err != aukio::Err.Ok { return a.err; }
        aukio::spawn_detached(tasks, echo_conn { a.stream, accepted });
        accepted += 1;
        n += 1;
    }
    return aukio::Err.Ok;
}

coro fn writer(s: aukio::TcpStream, id: i64) -> i64 yield aukio::Waits resume aukio::Event {
    var pos = 0;
    while pos < PAYLOAD {
        var n = CHUNK;
        if PAYLOAD - pos < n { n = PAYLOAD - pos; }
        fill(id, pos, n);
        let w = aukio::write_all(s, writer_buf(id)[..n]);
        guard w.err == aukio::Err.Ok else { return -1; }
        pos += n;
    }
    var stream = s;
    aukio::shutdown_write(stream);
    return pos;
}

// Reads until end of file and checks every byte. Returns the count, or -1 on a mismatch or a failure.
coro fn reader(s: aukio::TcpStream, id: i64) -> i64 yield aukio::Waits resume aukio::Event {
    var pos = 0;
    loop {
        let r = aukio::read(s, reader_buf(id));
        guard r.err == aukio::Err.Ok else { return -1; }
        if r.n == 0 { return pos; }
        if !verify(id, pos, r.n) { return -1; }
        pos += r.n;
    }
}

coro fn client(id: i64, port: u16) -> i64 yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    guard o.err == aukio::Err.Ok else { return -2; }
    var stream = o.stream;
    let c = aukio::connect(stream, aukio::localhost_v4(port));
    guard c == aukio::Err.Ok else { aukio::close(stream); return -3; }
    let j = aukio::join2(writer { stream, id }, reader { stream, id });
    let sent = result(j.a);
    let got = result(j.b);
    aukio::close(stream);
    if sent != PAYLOAD || got != PAYLOAD { return -4; }
    return got;
}

fn phase_echo() {
    aukio_testing::use_os();
    let l = aukio::tcp_listen(aukio::localhost_v4(0));
    print("listen: ", l.err);
    var listener = l.listener;
    let local = aukio::local_addr(listener);
    print("local address ok: ", local.err, " ", local.addr.port != 0, " ", local.addr.bytes[0], ".", local.addr.bytes[3]);
    accepted = 0;
    served_bytes = 0;
    let acc = aukio::spawn(tasks, acceptor { listener, CLIENTS });
    var handles: aukio::Handle<client>[8] = [aukio::Handle<client> { 0, 0 }; 8];
    for i in CLIENTS { handles[i] = aukio::spawn(tasks, client { i, local.addr.port }); }
    aukio::run(tasks);
    print("acceptor: ", aukio::take_result(tasks.acceptors, acc));
    var good = 0;
    for i in CLIENTS { if aukio::take_result(tasks.clients, handles[i]) == PAYLOAD { good += 1; } }
    print("clients echoed ", PAYLOAD, " bytes: ", good, " of ", CLIENTS, ", the server echoed ", served_bytes);
    aukio::close_listener(listener);
    print("the runtime holds ", aukio_testing::held());
}

coro fn connect_once(port: u16) -> aukio::Err yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    var stream = o.stream;
    let c = aukio::connect(stream, aukio::localhost_v4(port));
    aukio::close(stream);
    return c;
}

// Back-pressure: a client writes far more than the system's buffers hold while the server is not reading, so writes meet
// a full buffer and wait for the server to drain it.
let BULK: i64 = 12288000;

coro fn slow_reader(l: aukio::TcpListener) -> i64 yield aukio::Waits resume aukio::Event {
    let a = aukio::accept(l);
    guard a.err == aukio::Err.Ok else { return -1; }
    var stream = a.stream;
    aukio::sleep(150);
    var pos = 0;
    loop {
        let r = aukio::read(stream, reader_buf(0));
        guard r.err == aukio::Err.Ok else { aukio::close(stream); return -1; }
        if r.n == 0 { break; }
        if !verify(0, pos, r.n) { aukio::close(stream); return -2; }
        pos += r.n;
    }
    aukio::close(stream);
    return pos;
}

coro fn bulk_writer(port: u16) -> i64 yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    var stream = o.stream;
    let c = aukio::connect(stream, aukio::localhost_v4(port));
    guard c == aukio::Err.Ok else { aukio::close(stream); return -1; }
    var pos = 0;
    while pos < BULK {
        fill(0, pos, CHUNK);
        let w = aukio::write_all(stream, writer_buf(0));
        guard w.err == aukio::Err.Ok else { aukio::close(stream); return -2; }
        pos += CHUNK;
    }
    aukio::shutdown_write(stream);
    aukio::close(stream);
    return pos;
}

fn phase_backpressure() {
    aukio_testing::use_os();
    let l = aukio::tcp_listen(aukio::localhost_v4(0));
    var listener = l.listener;
    let port = aukio::local_addr(listener).addr.port;
    let s = aukio::spawn(tasks, slow_reader { listener });
    let w = aukio::spawn(tasks, bulk_writer { port });
    aukio::run(tasks);
    let sent = aukio::take_result(tasks.bulk_writers, w);
    let got = aukio::take_result(tasks.slow_readers, s);
    print("back-pressure: sent ", sent, " bytes, the slow reader got ", got, ", verified: ", got == sent);
    aukio::close_listener(listener);
}

fn phase_refused() {
    aukio_testing::use_os();
    let l = aukio::tcp_listen(aukio::localhost_v4(0));
    var listener = l.listener;
    let port = aukio::local_addr(listener).addr.port;
    aukio::close_listener(listener);
    let h = aukio::spawn(tasks, connect_once { port });
    aukio::run(tasks);
    print("connect to a closed port: ", aukio::take_result(tasks.connects, h));
    let again = aukio::tcp_listen(aukio::localhost_v4(0));
    var second = again.listener;
    let busy = aukio::tcp_listen(aukio::localhost_v4(aukio::local_addr(second).addr.port));
    print("listen on a port in use: ", busy.err);
    aukio::close_listener(second);
}

// The server closes a connection that holds unread data, which sends a reset instead of an end of file.
coro fn reset_server(l: aukio::TcpListener) yield aukio::Waits resume aukio::Event {
    let a = aukio::accept(l);
    guard a.err == aukio::Err.Ok else { return; }
    aukio::sleep(50);
    var stream = a.stream;
    aukio::close(stream);
}

coro fn reset_client(port: u16) -> aukio::Err yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    var stream = o.stream;
    let c = aukio::connect(stream, aukio::localhost_v4(port));
    guard c == aukio::Err.Ok else { return c; }
    let w = aukio::write_all(stream, scratch()[..100]);
    guard w.err == aukio::Err.Ok else { return w.err; }
    aukio::sleep(150);
    let r = aukio::read(stream, scratch());
    var second = aukio::read(stream, scratch());
    aukio::close(stream);
    print("after the reset: read ", r.err, " n ", r.n, ", then ", second.err);
    return r.err;
}

fn phase_reset() {
    aukio_testing::use_os();
    let l = aukio::tcp_listen(aukio::localhost_v4(0));
    var listener = l.listener;
    let port = aukio::local_addr(listener).addr.port;
    aukio::spawn_detached(tasks, reset_server { listener });
    let h = aukio::spawn(tasks, reset_client { port });
    aukio::run(tasks);
    aukio::take_result(tasks.reset_clients, h);
    aukio::close_listener(listener);
}

// Descriptor exhaustion: with no descriptor free, accept reports TooManyFiles and leaves the connection queued on Linux (macOS may drop it); once a
// descriptor is free again, a connection is accepted.
coro fn exhaust_server(l: aukio::TcpListener, soft: u64) yield aukio::Waits resume aukio::Event {
    aukio::sleep(20);
    var lim = Rlimit { 0, 0 };
    // Lower the soft limit to the lowest free descriptor, so the next one the process needs is refused.
    let free = dup(0);
    close(free);
    var resource: i32 = 8;
    if aukio_sys::os() == "linux" { resource = 7; }
    getrlimit(resource, lim);
    let old = lim.cur;
    lim.cur = free as u64;
    setrlimit(resource, lim);
    let first = aukio::accept(l);
    print("accept without a free descriptor: ", first.err);
    lim.cur = old;
    setrlimit(resource, lim);
    aukio::sleep(10);
    let second = aukio::accept(l);
    print("accept after backing off: ", second.err);
    if second.err == aukio::Err.Ok {
        var stream = second.stream;
        aukio::close(stream);
    }
}

coro fn exhaust_client(port: u16) yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    var stream = o.stream;
    let c = aukio::connect(stream, aukio::localhost_v4(port));
    guard c == aukio::Err.Ok else { aukio::close(stream); return; }
    // Linux keeps a connection that accept could not take; macOS may drop it. A second connection, made after the
    // server has its descriptors back, makes the test the same on both: the server accepts one or the other.
    aukio::sleep(60);
    let o2 = aukio::tcp_socket();
    var stream2 = o2.stream;
    let c2 = aukio::connect(stream2, aukio::localhost_v4(port));
    aukio::sleep(100);
    aukio::close(stream);
    aukio::close(stream2);
}

fn phase_exhaust() {
    aukio_testing::use_os();
    let l = aukio::tcp_listen(aukio::localhost_v4(0));
    var listener = l.listener;
    let port = aukio::local_addr(listener).addr.port;
    aukio::spawn_detached(tasks, exhaust_server { listener, 0 });
    aukio::spawn_detached(tasks, exhaust_client { port });
    aukio::run(tasks);
    aukio::close_listener(listener);
}

coro fn blocked_accept(l: aukio::TcpListener) -> aukio::Err yield aukio::Waits resume aukio::Event {
    let a = aukio::accept(l);
    return a.err;
}

coro fn blocked_read(l: aukio::TcpListener, port: u16) -> aukio::Err yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    var stream = o.stream;
    let c = aukio::connect(stream, aukio::localhost_v4(port));
    guard c == aukio::Err.Ok else { return c; }
    let r = aukio::read(stream, scratch());
    aukio::close(stream);
    return r.err;
}

fn phase_cancel_and_shutdown() {
    aukio_testing::use_os();
    let l = aukio::tcp_listen(aukio::localhost_v4(0));
    var listener = l.listener;
    let port = aukio::local_addr(listener).addr.port;
    let idle = aukio::tcp_listen(aukio::localhost_v4(0));
    var quiet = idle.listener;
    let a = aukio::spawn(tasks, blocked_accept { quiet });
    // The read has a peer that never sends: the connection waits in the first listener's queue.
    let r = aukio::spawn(tasks, blocked_read { listener, port });
    aukio::wait_until(tasks, aukio::now() + 50000000);
    aukio::cancel(tasks, a, 100);
    aukio::cancel(tasks, r, 100);
    aukio::run(tasks);
    print("cancelled accept: ", aukio::take_result(tasks.blocked_accepts, a), ", cancelled read: ", aukio::take_result(tasks.blocked_reads, r));
    // Tasks blocked on sockets when the program shuts down: the sockets are closed with them.
    aukio::spawn_detached(tasks, blocked_accept { quiet });
    aukio::spawn_detached(tasks, blocked_read { listener, port });
    aukio::wait_until(tasks, aukio::now() + 50000000);
    aukio::shutdown(tasks, 100);
    print("after shutdown: live ", aukio_testing::live(), ", runtime holds ", aukio_testing::held());
}

// Waiting to read without a buffer: the wait ends when bytes arrive (and reads them at once), under a deadline when nothing
// arrives, and when the peer closes (a read then reports the end of the stream).
coro fn readable_server(l: aukio::TcpListener) -> i64 yield aukio::Waits resume aukio::Event {
    let a = aukio::accept(l);
    guard a.err == aukio::Err.Ok else { return -1; }
    var stream = a.stream;
    let quiet = aukio::wait_readable(stream, 30);
    print("wait_readable on a quiet stream: ", quiet);
    let first = aukio::wait_readable(stream, -1);
    let r = aukio::read(stream, scratch());
    print("wait_readable with data: ", first, ", read ", r.n);
    let again = aukio::wait_readable(stream, 1000);
    let r2 = aukio::read(stream, scratch());
    print("wait_readable after close: ", again, ", read ", r2.n, " ", r2.err);
    aukio::close(stream);
    return r.n;
}

coro fn readable_client(port: u16) yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    var stream = o.stream;
    let c = aukio::connect(stream, aukio::localhost_v4(port));
    guard c == aukio::Err.Ok else { aukio::close(stream); return; }
    aukio::sleep(100);
    aukio::write_all(stream, scratch()[..7]);
    aukio::sleep(50);
    aukio::close(stream);
}

fn phase_wait_readable() {
    aukio_testing::use_os();
    let l = aukio::tcp_listen(aukio::localhost_v4(0));
    var listener = l.listener;
    let port = aukio::local_addr(listener).addr.port;
    let h = aukio::spawn(tasks, readable_server { listener });
    aukio::spawn_detached(tasks, readable_client { port });
    aukio::run(tasks);
    aukio::take_result(tasks.readable_servers, h);
    aukio::close_listener(listener);
}

// The IPv6 loopback, when the machine has one.
coro fn v6_echo(l: aukio::TcpListener) -> i64 yield aukio::Waits resume aukio::Event {
    let a = aukio::accept(l);
    guard a.err == aukio::Err.Ok else { return -1; }
    var stream = a.stream;
    let r = aukio::read(stream, scratch());
    let w = aukio::write_all(stream, scratch()[..r.n]);
    aukio::close(stream);
    return r.n;
}

coro fn v6_client(port: u16) -> i64 yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket(true);
    var stream = o.stream;
    let c = aukio::connect(stream, aukio::localhost_v6(port));
    guard c == aukio::Err.Ok else { aukio::close(stream); return -1; }
    let peer = aukio::peer_addr(stream);
    if peer.err != aukio::Err.Ok || !peer.addr.v6 || peer.addr.bytes[15] != 1 { print("ipv6 failed: the peer address is wrong"); }
    aukio::set_nodelay(stream, true);
    let w = aukio::write_all(stream, bufs[49 * CHUNK..49 * CHUNK + 5]);
    let r = aukio::read(stream, bufs[50 * CHUNK..51 * CHUNK]);
    aukio::close(stream);
    return r.n;
}

fn phase_ipv6() {
    aukio_testing::use_os();
    let l = aukio::tcp_listen(aukio::localhost_v6(0));
    if l.err != aukio::Err.Ok {
        print("note ipv6 unavailable: ", l.err);
        return;
    }
    var listener = l.listener;
    let port = aukio::local_addr(listener).addr.port;
    for k in 5 { bufs[49 * CHUNK + k] = 'a' + k as u8; }
    let s = aukio::spawn(tasks, v6_echo { listener });
    let c = aukio::spawn(tasks, v6_client { port });
    aukio::run(tasks);
    let served = aukio::take_result(tasks.v6_servers, s);
    let echoed = aukio::take_result(tasks.v6_clients, c);
    if served != 5 || echoed != 5 { print("ipv6 failed: echoed ", served, " and ", echoed, " bytes"); }
    print("note ipv6 echo checked");
    aukio::close_listener(listener);
}

fn phase_parse() {
    let a = aukio::parse_addr("192.168.1.20:8080");
    print("parse v4: ", a.err, " ", a.addr.bytes[0], ".", a.addr.bytes[1], ".", a.addr.bytes[2], ".", a.addr.bytes[3], " port ", a.addr.port);
    let b = aukio::parse_addr("[2001:db8::1]:443");
    print("parse v6: ", b.err, " ", b.addr.v6, " ", b.addr.bytes[0], " ", b.addr.bytes[1], " ", b.addr.bytes[2], " ", b.addr.bytes[3], " ", b.addr.bytes[14], " ", b.addr.bytes[15], " port ", b.addr.port);
    let c = aukio::parse_addr("[::1]:7");
    print("parse loopback: ", c.err, " ", c.addr.bytes[15], " port ", c.addr.port);
    print("parse bad: ", aukio::parse_addr("1.2.3:80").err, " ", aukio::parse_addr("1.2.3.4").err, " ", aukio::parse_addr("1.2.3.4:99999").err,
          " ", aukio::parse_addr("[1::2::3]:80").err, " ", aukio::parse_addr("[::1]").err);
}

root struct Tasks {
    servers:          aukio::Cell<echo_conn>[>..]       = [],
    acceptors:        aukio::Cell<acceptor>[>..]        = [],
    writers:          aukio::Cell<writer>[>..]          = [],
    readers:          aukio::Cell<reader>[>..]          = [],
    clients:          aukio::Cell<client>[>..]          = [],
    connects:         aukio::Cell<connect_once>[>..]    = [],
    slow_readers:     aukio::Cell<slow_reader>[>..]     = [],
    bulk_writers:     aukio::Cell<bulk_writer>[>..]     = [],
    reset_servers:    aukio::Cell<reset_server>[>..]    = [],
    reset_clients:    aukio::Cell<reset_client>[>..]    = [],
    exhaust_servers:  aukio::Cell<exhaust_server>[>..]  = [],
    exhaust_clients:  aukio::Cell<exhaust_client>[>..]  = [],
    blocked_accepts:  aukio::Cell<blocked_accept>[>..]  = [],
    blocked_reads:    aukio::Cell<blocked_read>[>..]    = [],
    v6_servers:       aukio::Cell<v6_echo>[>..]         = [],
    v6_clients:       aukio::Cell<v6_client>[>..]       = [],
    readable_servers: aukio::Cell<readable_server>[>..] = [],
    readable_clients: aukio::Cell<readable_client>[>..] = [],
}
var tasks: Tasks = Tasks { .. };

fn main() {
    phase_parse();
    phase_echo();
    phase_backpressure();
    phase_refused();
    phase_reset();
    phase_exhaust();
    phase_cancel_and_shutdown();
    phase_wait_readable();
    phase_ipv6();
    print("done");
}
