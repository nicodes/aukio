// The simulation backend: in-memory streams with blocking, half-close and reset, seeded fault injection, and
// byte-for-byte determinism for a given seed.
import aukio from "../..";
import platform.aukio;

let MESSAGE: const u8[:] = "the quick brown fox jumps over the lazy dog, twice: the quick brown fox";
// Frames that hold slices of two different globals cannot be handed back together by a combinator, and slices of
// string literals cannot either (draft 41), so every buffer is a range of this one array.
var io:    u8[256] = [0; 256];
var trace: u64     = 0;
var reply: u8[>..] = [];

fn load_message() { for i in MESSAGE.len { io[64 + i] = MESSAGE[i]; } }

fn note(a: i64, b: i64) { trace = (trace * 1000003) ^ ((a as u64) * 7919) ^ (b as u64); }

// Echoes whatever arrives until end of file, then closes. Returns the number of bytes echoed.
coro fn server(s: aukio::TcpStream) -> i64 yield aukio::Waits resume aukio::Event {
    var stream = s;
    var total = 0;
    loop {
        let r = aukio::read(stream, io[..16]);
        note(r.n, aukio::now());
        guard r.err == aukio::Err.Ok && r.n > 0 else { print("server stops: ", r.err, " n ", r.n); break; }
        let w = aukio::write_all(stream, io[..r.n]);
        guard w.err == aukio::Err.Ok else { print("server write failed: ", w.err); break; }
        total += r.n;
    }
    aukio::close(stream);
    return total;
}

coro fn sender(s: aukio::TcpStream) -> aukio::Err yield aukio::Waits resume aukio::Event {
    let w = aukio::write_all(s, io[64..64 + MESSAGE.len]);
    note(w.n, aukio::now());
    return w.err;
}

coro fn receiver(s: aukio::TcpStream, want: i64) -> i64 yield aukio::Waits resume aukio::Event {
    var got = 0;
    while got < want {
        let r = aukio::read(s, io[32..48]);
        note(r.n, aukio::now());
        guard r.err == aukio::Err.Ok && r.n > 0 else { return got; }
        reply.append(io[32..32 + r.n]);
        got += r.n;
    }
    return got;
}

coro fn client(s: aukio::TcpStream) -> i64 yield aukio::Waits resume aukio::Event {
    var stream = s;
    let j = aukio::join2(sender { stream }, receiver { stream, MESSAGE.len });
    let sent = result(j.a);
    let got = result(j.b);
    print("client sent ", sent, ", received ", got, " bytes");
    aukio::shutdown_write(stream);
    // The server sees end of file, closes, and the client then sees end of file too.
    let tail = aukio::read(stream, io[32..48]);
    print("client after the server closed: n ", tail.n, " err ", tail.err);
    aukio::close(stream);
    return got;
}

// Reads until the peer resets.
coro fn reader(s: aukio::TcpStream) -> aukio::Err yield aukio::Waits resume aukio::Event {
    var stream = s;
    loop {
        let r = aukio::read(stream, io[..16]);
        if r.err != aukio::Err.Ok { return r.err; }
        if r.n == 0 { return aukio::Err.Closed; }
    }
}

coro fn writer(s: aukio::TcpStream, ms: i64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    var stream = s;
    loop {
        let w = aukio::write(stream, "ping");
        if w.err != aukio::Err.Ok { return w.err; }
        aukio::sleep(ms);
    }
}

root struct Tasks {
    servers:   aukio::Cell<server>[>..]   = [],
    clients:   aukio::Cell<client>[>..]   = [],
    senders:   aukio::Cell<sender>[>..]   = [],
    receivers: aukio::Cell<receiver>[>..] = [],
    readers:   aukio::Cell<reader>[>..]   = [],
    writers:   aukio::Cell<writer>[>..]   = [],
}
var tasks: Tasks = Tasks { .. };

fn echo_run(seed: i64, capacity: i64, rates: aukio_testing::Faults) -> u64 {
    aukio_testing::reset(tasks, seed);
    aukio_testing::faults(seed, rates);
    trace = 0;
    reply.clear();
    load_message();
    let p = aukio_testing::pipe(capacity);
    let s = aukio::spawn(tasks, server { p.b });
    let c = aukio::spawn(tasks, client { p.a });
    aukio::run(tasks);
    print("server echoed ", aukio::take_result(tasks.servers, s), ", client got ", aukio::take_result(tasks.clients, c), ", reply is the message: ", reply[..] == MESSAGE);
    print("held ", aukio_testing::held(), " slots ", aukio_testing::slots_in_use());
    return trace;
}

fn main() {
    print("== echo through a pipe that holds 8 bytes");
    let none = aukio_testing::Faults {};
    echo_run(1, 8, none);

    print("== the same through a pipe that holds 4096 bytes");
    echo_run(1, 4096, none);

    print("== faults: short and spurious reads and writes, the same seed twice, then another seed");
    let rough = aukio_testing::Faults { again: 250, short_io: 400, reset: 0 };
    let a = echo_run(7, 8, rough);
    let b = echo_run(7, 8, rough);
    let c = echo_run(8, 8, rough);
    print("same seed same trace: ", a == b, "; different seed different trace: ", a != c);

    print("== a reset fails both ends");
    aukio_testing::reset(tasks, 3);
    aukio_testing::faults(3, aukio_testing::Faults { again: 0, short_io: 0, reset: 150 });
    let p = aukio_testing::pipe(64);
    let w = aukio::spawn(tasks, writer { p.a, 3 });
    let r = aukio::spawn(tasks, reader { p.b });
    aukio::run(tasks);
    print("writer ", aukio::take_result(tasks.writers, w), " reader ", aukio::take_result(tasks.readers, r));

    print("== closing wakes the peer");
    aukio_testing::reset(tasks, 4);
    var q = aukio_testing::pipe(64);
    let rd = aukio::spawn(tasks, reader { q.b });
    aukio::wait_until(tasks, aukio::now() + 1000000);
    aukio::close(q.a);
    aukio::run(tasks);
    print("reader ", aukio::take_result(tasks.readers, rd), " handle after close ", q.a.source);
    aukio::close(q.b);
    print("held ", aukio_testing::held());

    print("== a host plays one end of a stream without a task");
    aukio_testing::reset(tasks, 5);
    var h = aukio_testing::pipe(8);
    let w1 = aukio_testing::write(h.a, "0123456789");
    print("wrote ", w1.n, " ", w1.err);
    let w2 = aukio_testing::write(h.a, "ab");
    print("full: ", w2.n, " ", w2.err);
    var buf: u8[16] = [0; 16];
    let r1 = aukio_testing::read(h.b, buf[..]);
    print("read ", r1.n, " ", buf[..r1.n]);
    let r2 = aukio_testing::read(h.b, buf[..]);
    print("empty: ", r2.n, " ", r2.err);
    aukio::shutdown_write(h.a);
    let r3 = aukio_testing::read(h.b, buf[..]);
    print("end of file: ", r3.n, " ", r3.err);
    aukio::close(h.a);
    aukio::close(h.b);
    print("held ", aukio_testing::held());
}
