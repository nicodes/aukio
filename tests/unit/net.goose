// TCP on the simulation backend: listeners, connects and accepts between tasks of one program, with the failure paths of
// real sockets injected from a seed (descriptor exhaustion, connections dropped before accept, refused and slow connects,
// resets), and the same trace for the same seed.
import aukio from "../..";
import platform.aukio;

let MESSAGE: const u8[:] = "hello over a simulated socket";
// Every buffer is a range of one array: frames holding slices of two globals cannot be returned by a combinator (draft 41).
var io:       u8[512] = [0; 512];
var trace:    u64     = 0;
var served:   i64     = 0;
var backoffs: i64     = 0;

fn note(a: i64, b: i64) { trace = (trace * 1000003) ^ ((a as u64) * 7919) ^ (b as u64); }
fn load() { for i in MESSAGE.len { io[256 + i] = MESSAGE[i]; } }

coro fn echo(s: aukio::TcpStream, id: i64) -> i64 yield aukio::Waits resume aukio::Event {
    var stream = s;
    var total = 0;
    loop {
        let r = aukio::read(stream, io[id * 32..id * 32 + 32]);
        guard r.err == aukio::Err.Ok && r.n > 0 else { break; }
        let w = aukio::write_all(stream, io[id * 32..id * 32 + r.n]);
        guard w.err == aukio::Err.Ok else { break; }
        total += r.n;
    }
    aukio::close(stream);
    served += total;
    return total;
}

// Accepts connections until `count` were accepted, backing off when the system is out of descriptors.
coro fn acceptor(l: aukio::TcpListener, count: i64) -> i64 yield aukio::Waits resume aukio::Event {
    var n = 0;
    while n < count {
        let a = aukio::accept(l);
        note(n, aukio::now());
        if a.err == aukio::Err.Again { continue; }
        if a.err == aukio::Err.TooManyFiles {
            backoffs += 1;
            aukio::sleep(50);
            continue;
        }
        guard a.err == aukio::Err.Ok else { return -1; }
        aukio::spawn_detached(tasks, echo { a.stream, n });
        n += 1;
    }
    return n;
}

// Connects, sends the message, reads the echo back, and closes.
coro fn client(port: u16, id: i64) -> i64 yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    guard o.err == aukio::Err.Ok else { return -2; }
    var stream = o.stream;
    let c = aukio::connect(stream, aukio::localhost_v4(port));
    note(id, aukio::now());
    if c != aukio::Err.Ok {
        aukio::close(stream);
        return -1;
    }
    let w = aukio::write_all(stream, io[256..256 + MESSAGE.len]);
    guard w.err == aukio::Err.Ok else { aukio::close(stream); return -3; }
    var got = 0;
    while got < MESSAGE.len {
        let r = aukio::read(stream, io[320 + got..320 + MESSAGE.len]);
        guard r.err == aukio::Err.Ok && r.n > 0 else { break; }
        got += r.n;
    }
    aukio::close(stream);
    return got;
}

coro fn connect_only(port: u16) -> aukio::Err yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    var stream = o.stream;
    let c = aukio::connect(stream, aukio::localhost_v4(port));
    aukio::close(stream);
    return c;
}

// A connect under a deadline: when it expires the caller still owns the stream and closes it.
coro fn connect_with_deadline(port: u16, ms: i64) -> bool yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    var stream = o.stream;
    let t = aukio::timeout(ms, aukio::connect { stream, aukio::localhost_v4(port) });
    if t.finished { print("connected: ", result(t.child)); }
    aukio::close(stream);
    return t.finished;
}

coro fn waiting_acceptor(l: aukio::TcpListener) -> aukio::Err yield aukio::Waits resume aukio::Event {
    let a = aukio::accept(l);
    return a.err;
}

// aukio::wait_readable on a simulated stream: it waits while the inbox is empty, ends when bytes arrive and when the peer closes.
coro fn quiet_reader(l: aukio::TcpListener) -> i64 yield aukio::Waits resume aukio::Event {
    let a = aukio::accept(l);
    guard a.err == aukio::Err.Ok else { return -1; }
    var stream = a.stream;
    let quiet = aukio::wait_readable(stream, 5);
    print("wait_readable while nothing was sent: ", quiet);
    let first = aukio::wait_readable(stream, -1);
    let r = aukio::read(stream, io[0..32]);
    print("wait_readable with data: ", first, ", read ", r.n);
    let again = aukio::wait_readable(stream, 1000);
    let r2 = aukio::read(stream, io[0..32]);
    print("wait_readable after close: ", again, ", read ", r2.n, " ", r2.err);
    aukio::close(stream);
    return r.n;
}

coro fn late_writer(port: u16) yield aukio::Waits resume aukio::Event {
    let o = aukio::tcp_socket();
    var stream = o.stream;
    aukio::connect(stream, aukio::localhost_v4(port));
    aukio::sleep(20);
    aukio::write_all(stream, io[256..263]);
    aukio::sleep(20);
    aukio::close(stream);
}

root struct Tasks {
    quiet:     aukio::Cell<quiet_reader>[>..]          = [],
    late:      aukio::Cell<late_writer>[>..]           = [],
    echoes:    aukio::Cell<echo>[>..]                  = [],
    acceptors: aukio::Cell<acceptor>[>..]              = [],
    clients:   aukio::Cell<client>[>..]                = [],
    connects:  aukio::Cell<connect_only>[>..]          = [],
    deadlines: aukio::Cell<connect_with_deadline>[>..] = [],
    waiting:   aukio::Cell<waiting_acceptor>[>..]      = [],
}
var tasks: Tasks = Tasks { .. };

fn run_clients(seed: i64, count: i64, rates: aukio_testing::Faults) -> u64 {
    aukio_testing::reset(tasks, seed);
    aukio_testing::faults(seed, rates);
    aukio_testing::stream_capacity(16);
    trace = 0;
    served = 0;
    backoffs = 0;
    load();
    let l = aukio::tcp_listen(aukio::any_v4(0));
    var listener = l.listener;
    let port = aukio::local_addr(listener).addr.port;
    let a = aukio::spawn(tasks, acceptor { listener, count });
    var handles: aukio::Handle<client>[8] = [aukio::Handle<client> { 0, 0 }; 8];
    for i in count { handles[i] = aukio::spawn(tasks, client { port, i }); }
    aukio::run(tasks);
    var good = 0;
    var failed = 0;
    for i in count { if aukio::take_result(tasks.clients, handles[i]) == MESSAGE.len { good += 1; } else { failed += 1; } }
    print("acceptor took ", aukio::take_result(tasks.acceptors, a), ", ", good, " clients got the echo, ", failed, " failed, the server echoed ", served, " bytes, backed off ", backoffs, " times");
    aukio::close_listener(listener);
    print("the runtime holds ", aukio_testing::held());
    return trace;
}

fn main() {
    print("== five clients and an acceptor, a 16-byte buffer each way");
    let none = aukio_testing::Faults {};
    run_clients(1, 5, none);

    print("== descriptor exhaustion makes the acceptor back off");
    run_clients(2, 5, aukio_testing::Faults { no_files: 500, .. });

    print("== delayed connects, short and spurious reads, the same seed twice, then another");
    let rough = aukio_testing::Faults { again: 200, short_io: 300, connect_delay_ms: 20, .. };
    let a = run_clients(7, 6, rough);
    let b = run_clients(7, 6, rough);
    let c = run_clients(8, 6, rough);
    print("same seed same trace: ", a == b, "; different seed different trace: ", a != c);

    print("== connections dropped before accept");
    aukio_testing::reset(tasks, 11);
    aukio_testing::faults(11, aukio_testing::Faults { aborted: 400, .. });
    let l1 = aukio::tcp_listen(aukio::any_v4(0));
    var lis = l1.listener;
    let p1 = aukio::local_addr(lis).addr.port;
    let acc = aukio::spawn(tasks, acceptor { lis, 3 });
    for i in 6 { aukio::spawn_detached(tasks, client { p1, i }); }
    load();
    aukio::wait_until(tasks, aukio::now() + 1000000000);
    print("acceptor finished: ", aukio::is_done(acc), ", took ", if aukio::is_done(acc) { aukio::take_result(tasks.acceptors, acc) } else { -1 });
    aukio::shutdown(tasks, 100);
    print("after shutdown: live ", aukio_testing::live(), ", the runtime holds ", aukio_testing::held());

    print("== refused, address in use, and a closed listener");
    aukio_testing::reset(tasks, 5);
    let busy = aukio::tcp_listen(aukio::any_v4(9000));
    var bl = busy.listener;
    print("second listen on the same port: ", aukio::tcp_listen(aukio::any_v4(9000)).err);
    let r1 = aukio::spawn(tasks, connect_only { 9001 });
    let r2 = aukio::spawn(tasks, connect_only { 9000 });
    let quiet = aukio::tcp_listen(aukio::any_v4(9002));
    var quiet_listener = quiet.listener;
    let w = aukio::spawn(tasks, waiting_acceptor { quiet_listener });
    aukio::wait_until(tasks, aukio::now() + 1000000);
    print("connect to nothing: ", aukio::take_result(tasks.connects, r1), ", connect to the listener: ", aukio::take_result(tasks.connects, r2));
    aukio::cancel(tasks, w, 10);
    aukio::run(tasks);
    print("cancelled accept: ", aukio::take_result(tasks.waiting, w));
    aukio::close_listener(quiet_listener);
    aukio::close_listener(bl);
    print("listener handle after close ", bl.source, ", connections still queued: dropped with the listener, the runtime holds ", aukio_testing::held());

    print("== a connect that takes too long is stopped by its deadline");
    aukio_testing::reset(tasks, 6);
    aukio_testing::faults(6, aukio_testing::Faults { connect_delay_ms: 500, .. });
    let sl = aukio::tcp_listen(aukio::any_v4(9100));
    var slow = sl.listener;
    let d1 = aukio::spawn(tasks, connect_with_deadline { 9100, 1 });
    let d2 = aukio::spawn(tasks, connect_with_deadline { 9100, 2000 });
    aukio::run(tasks);
    print("deadline 1 ms finished: ", aukio::take_result(tasks.deadlines, d1), ", deadline 2000 ms finished: ", aukio::take_result(tasks.deadlines, d2));
    aukio::close_listener(slow);
    print("the runtime holds ", aukio_testing::held());

    print("== refused and timed-out connects by fault");
    aukio_testing::reset(tasks, 9);
    aukio_testing::faults(9, aukio_testing::Faults { refused: 1000, .. });
    let fl = aukio::tcp_listen(aukio::any_v4(9200));
    var fault_listener = fl.listener;
    let f1 = aukio::spawn(tasks, connect_only { 9200 });
    aukio::run(tasks);
    print("refused by fault: ", aukio::take_result(tasks.connects, f1));
    aukio_testing::faults(9, aukio_testing::Faults { timed_out: 1000, .. });
    let f2 = aukio::spawn(tasks, connect_only { 9200 });
    aukio::run(tasks);
    print("timed out by fault: ", aukio::take_result(tasks.connects, f2));
    aukio::close_listener(fault_listener);
    print("the runtime holds ", aukio_testing::held());

    print("== waiting to read without a buffer");
    aukio_testing::reset(tasks, 11);
    let ql = aukio::tcp_listen(aukio::any_v4(9300));
    var quiet_listener = ql.listener;
    let qr = aukio::spawn(tasks, quiet_reader { quiet_listener });
    aukio::spawn_detached(tasks, late_writer { 9300 });
    aukio::run(tasks);
    print("the reader got ", aukio::take_result(tasks.quiet, qr), " bytes");
    aukio::close_listener(quiet_listener);
    print("the runtime holds ", aukio_testing::held());

    print("== addresses");
    let q = aukio::parse_addr("10.0.0.7:5432");
    print(q.err, " ", q.addr.bytes[0], ".", q.addr.bytes[1], ".", q.addr.bytes[2], ".", q.addr.bytes[3], " ", q.addr.port);
    print(aukio::parse_addr("[2001:db8::2]:80").addr.bytes[15], " ", aukio::parse_addr("[::]:80").err, " ", aukio::parse_addr("nonsense").err);
}
