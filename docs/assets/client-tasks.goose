// tasks.goose
// A TCP client with a connect deadline, back-off and a graceful close, talking to a server in the same program over the
// simulation backend. The same code runs against real sockets: only `use_sim` in main.goose changes.

// Every buffer is a range of this one array: frames that hold slices of two different globals cannot be handed back
// together by a combinator (draft 41).
var io: u8[128] = [0; 128];

// Starts listening after a delay, so the client's first attempts find nothing there. Echoes one connection until its
// peer is done writing, then closes.
coro fn server(port: u16, delay_ms: i64) yield aukio::Waits resume aukio::Event {
    aukio::sleep(delay_ms);
    let l = aukio::tcp_listen(aukio::any_v4(port));
    guard l.err == aukio::Err.Ok else { print("listen failed: ", l.err); return; }
    var listener = l.listener;
    let a = aukio::accept(listener);
    guard a.err == aukio::Err.Ok else { print("accept failed: ", a.err); return; }
    var stream = a.stream;
    loop {
        let r = aukio::read(stream, io[..64]);
        guard r.err == aukio::Err.Ok && r.n > 0 else { break; }
        let w = aukio::write_all(stream, io[..r.n]);
        guard w.err == aukio::Err.Ok else { break; }
    }
    aukio::close(stream);
    aukio::close_listener(listener);
}

// Connects with a 500 ms deadline, retrying after a pause that grows, then sends a message, closes its writing half and
// reads the echo until the server closes too. Returns the number of bytes echoed, or -1.
coro fn fetch(port: u16, message_len: i64) -> i64 yield aukio::Waits resume aukio::Event {
    for attempt in 5 {
        let o = aukio::tcp_socket();
        guard o.err == aukio::Err.Ok else { return -1; }
        var stream = o.stream;
        let t = aukio::timeout(500, aukio::connect { stream, aukio::localhost_v4(port) });
        let e = if t.finished { result(t.child) } else { aukio::Err.TimedOut };
        if e != aukio::Err.Ok {
            // The caller owns the stream, so a failed or stopped connect is closed here.
            print("attempt ", attempt, " at ", aukio::now() / 1000000, " ms: ", e);
            aukio::close(stream);
            aukio::sleep(100 * (attempt + 1));
            continue;
        }
        print("connected at ", aukio::now() / 1000000, " ms");
        let w = aukio::write_all(stream, io[64..64 + message_len]);
        guard w.err == aukio::Err.Ok else { aukio::close(stream); return -1; }
        aukio::shutdown_write(stream);                    // the server sees the end of the request
        var got = 0;
        loop {
            let r = aukio::read(stream, io[96 + got..96 + message_len]);
            guard r.err == aukio::Err.Ok && r.n > 0 else { break; }
            got += r.n;
        }
        aukio::close(stream);
        return got;
    }
    return -1;
}

root struct Tasks {
    servers: aukio::Cell<server>[>..] = [],
    fetches: aukio::Cell<fetch>[>..]  = [],
}
var tasks: Tasks = Tasks { .. };
