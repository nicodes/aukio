import src.types.types;
import src.core.net;

// Every task kind needs a reachable yield (draft 28), so an operation that may finish at once carries one that
// never runs. The socket operations report `Err.Unsupported` until the TCP milestone.

// Waits for a connection on `listener`.
coro fn aukio_accept(listener: aukio::TcpListener) -> aukio::Accept yield aukio::Waits resume aukio::Event {
    if false { let ev = yield aukio::Waits {}; }
    return aukio::Accept { aukio::Err.Unsupported, aukio::TcpStream {} };
}

// Reads into `buf`, waiting if nothing is available.
coro fn aukio_read(stream: aukio::TcpStream, buf: u8[:]) -> aukio::IoResult yield aukio::Waits resume aukio::Event {
    if false { let ev = yield aukio::Waits {}; }
    return aukio::IoResult { aukio::Err.Unsupported, 0 };
}

// Writes all of `data`, waiting as needed.
coro fn aukio_write_all(stream: aukio::TcpStream, data: const u8[:]) -> aukio::IoResult yield aukio::Waits resume aukio::Event {
    if false { let ev = yield aukio::Waits {}; }
    return aukio::IoResult { aukio::Err.Unsupported, 0 };
}
