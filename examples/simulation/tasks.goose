// tasks.goose
// A client and a server talk over an in-memory stream on the simulation backend. The stream holds 8 bytes, so both
// sides must wait for each other, and injected faults make reads and writes short or spurious.

// Every buffer is a range of this one array: frames that hold slices of two different globals cannot be handed back
// together by a combinator (draft 41).
var io: u8[64] = [0; 64];

// Echoes what arrives until the client closes its end. Returns the number of bytes echoed.
coro fn server(s: aukio::TcpStream) -> i64 yield aukio::Waits resume aukio::Event {
    var stream = s;
    var total = 0;
    loop {
        let r = aukio::read(stream, io[..8]);
        guard r.err == aukio::Err.Ok && r.n > 0 else { break; }
        let w = aukio::write_all(stream, io[..r.n]);
        guard w.err == aukio::Err.Ok else { break; }
        total += r.n;
    }
    aukio::close(stream);
    return total;
}

// Sends a message, reads the echo back, and does it again after 10 milliseconds, a number of times.
coro fn client(s: aukio::TcpStream, rounds: i64) -> i64 yield aukio::Waits resume aukio::Event {
    var stream = s;
    var echoed = 0;
    for round in rounds {
        let text = "round x, hello";
        for i in text.len { io[32 + i] = text[i]; }
        io[32 + 6] = '0' + round as u8;
        let w = aukio::write_all(stream, io[32..32 + text.len]);
        guard w.err == aukio::Err.Ok else { break; }
        var got = 0;
        while got < text.len {
            let r = aukio::read(stream, io[48 + got..48 + text.len]);
            guard r.err == aukio::Err.Ok && r.n > 0 else { break; }
            got += r.n;
        }
        print("at ", aukio::now() / 1000000, " ms the client read back: ", io[48..48 + got]);
        echoed += got;
        aukio::sleep(10);
    }
    aukio::close(stream);
    return echoed;
}

root struct Tasks {
    servers: aukio::Cell<server>[>..] = [],
    clients: aukio::Cell<client>[>..] = [],
}
var tasks: Tasks = Tasks { .. };
