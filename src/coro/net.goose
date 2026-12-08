import src.types.types;
import src.core.state;
import src.core.leaf;
import src.io.source;
import src.io.net;
import src.sim.pipe;
import src.coro.leaves;

// Waits for a connection on `listener`. Sockets are not implemented yet: the result is `Err.Unsupported`.
coro fn aukio_accept(listener: aukio::TcpListener) -> aukio::Accepted yield aukio::Waits resume aukio::Event {
    if false { let ev = yield aukio::Waits {}; }
    return aukio::Accepted { aukio::Err.Unsupported, aukio::TcpStream {} };
}

// Reads into `out`, waiting until at least one byte can be read. `n` is 0 with `Err.Ok` at end of file. Stops with
// `Err.Cancelled` when the task is asked to stop, and with `Err.Reset` when the stream failed.
coro fn aukio_read(stream: aukio::TcpStream, out: u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return aukio::Io { 0, aukio::Err.Cancelled }; }
        if aukio::detail_budget_spent() {
            let e = aukio_yield_now();
            if e != aukio::Err.Ok { return aukio::Io { 0, e }; }
        }
        let r = aukio::detail_pipe_try_read(stream.source, out);
        if r.err != aukio::Err.Again {
            aukio::detail_spend();
            return r;
        }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Readable { stream.source });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Io { 0, aukio::Err.Cancelled }; }
    }
}

// Writes some of `data`, waiting until at least one byte can be written. `n` is the number of bytes accepted.
coro fn aukio_write(stream: aukio::TcpStream, data: const u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return aukio::Io { 0, aukio::Err.Cancelled }; }
        if aukio::detail_budget_spent() {
            let e = aukio_yield_now();
            if e != aukio::Err.Ok { return aukio::Io { 0, e }; }
        }
        let r = aukio::detail_pipe_try_write(stream.source, data);
        if r.err != aukio::Err.Again {
            aukio::detail_spend();
            return r;
        }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Writable { stream.source });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Io { 0, aukio::Err.Cancelled }; }
    }
}

// Writes all of `data`, waiting as needed. On an error `n` is the number of bytes written before it, so a caller can
// tell a clean failure from a partial write. A timeout or select that drops this call leaves the stream mid-message:
// close such a stream.
coro fn aukio_write_all(stream: aukio::TcpStream, data: const u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    var done = 0;
    while done < data.len {
        let r = aukio_write(stream, data[done..]);
        done += r.n;
        if r.err != aukio::Err.Ok { return aukio::Io { done, r.err }; }
    }
    return aukio::Io { done, aukio::Err.Ok };
}
