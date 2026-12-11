// tasks.goose: the echo server the comparison benchmark measures. Per-connection state lives in the application's pool,
// as in examples/echo; the buffer is the only large part, and the Tokio program it is compared with holds a buffer of
// the same size per connection.
import slot_pool;

let BUF: i64 = 4096;

struct Conn { stream: aukio::TcpStream, buf: u8[4096] }
var conns = slot_pool<Conn> {};

coro fn serve(c: Conn&<u32 in conns.items>) yield aukio::Waits resume aukio::Event {
    loop {
        let r = aukio::read(c.stream, c.buf[..]);
        guard r.err == aukio::Err.Ok && r.n > 0 else { break; }
        let w = aukio::write_all(c.stream, c.buf[..r.n]);
        guard w.err == aukio::Err.Ok else { break; }
    }
    aukio::close(c.stream);
    conns.free_ref(c);
}

coro fn accept_loop(port: u16) yield aukio::Waits resume aukio::Event {
    let l = aukio::tcp_listen(aukio::any_v4(port), 4096);
    guard l.err == aukio::Err.Ok else { print("listen failed: ", l.err); return; }
    print("listening on ", port);
    loop {
        let a = aukio::accept(l.listener);
        if a.err == aukio::Err.Again { continue; }
        if a.err != aukio::Err.Ok { aukio::sleep(50); continue; }
        aukio::set_nodelay(a.stream, true);
        let ci = conns.alloc_index(Conn { stream: a.stream, .. });
        aukio::spawn_detached(tasks, serve { conns.items[ci] });
    }
}

root struct Tasks { servers: aukio::Cell<serve>[>..] = [], acceptors: aukio::Cell<accept_loop>[>..] = [] }
var tasks: Tasks = Tasks { .. };
