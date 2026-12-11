// tasks.goose
import slot_pool;

// Per-connection state lives in the app's pool; frames refer to it by a 4-byte link.
// The buffer must live here, outside the frame: a coroutine cannot pass its own
// locals by reference to the coroutines it calls.
struct Conn { stream: aukio::TcpStream, buf: u8[4096] }
var conns = slot_pool<Conn> {};

coro fn serve(c: Conn&<u32 in conns.items>) yield aukio::Waits resume aukio::Event {
    loop {
        let r = aukio::read(c.stream, c.buf[..]);   // reads into the slice, waiting if needed
        guard r.err == aukio::Err.Ok && r.n > 0 else { break; }
        let w = aukio::write_all(c.stream, c.buf[..r.n]);
        guard w.err == aukio::Err.Ok else { break; }
    }
    aukio::close(c.stream);
    conns.free_ref(c);
}

coro fn accept_loop(port: u16) yield aukio::Waits resume aukio::Event {
    let l = aukio::tcp_listen(aukio::any_v4(port));     // listen never waits: an ordinary fn
    guard l.err == aukio::Err.Ok else { print("listen failed: ", l.err); return; }
    loop {
        let a = aukio::accept(l.listener);
        if a.err == aukio::Err.Again { continue; }       // a peer gave up before accept: retry
        if a.err != aukio::Err.Ok { aukio::sleep(50); continue; }   // out of fds: back off (3.13)
        let ci = conns.alloc_index(Conn { stream: a.stream, .. });
        aukio::spawn_detached(tasks, serve { conns.items[ci] });
    }
}

root struct Tasks { servers: aukio::Cell<serve>[>..] = [], acceptors: aukio::Cell<accept_loop>[>..] = [] }
var tasks: Tasks = Tasks { .. };
