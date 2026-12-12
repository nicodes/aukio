import src.types.types;
import src.core.state;
import src.core.leaf;
import src.io.source;
import src.io.net;
import src.io.sock;
import src.sim.pipe;
import src.sim.net;
import src.coro.leaves;

// Waits for a connection on `listener`. `Err.Ok` with the new stream; `Err.TooManyFiles` when the process or the system
// is out of descriptors or memory, in which case the connection stays queued on Linux (macOS may drop it) and the caller should back off (for example
// `aukio::sleep(50)`) before accepting again, since the listener stays readable and a retry would spin; `Err.Again` when
// a connection was dropped before accept and the budget ran out (try again). A connection aborted before accept is
// skipped. Only one task may wait on a listener at a time: to spread connections over tasks, hand the streams over a
// channel. Stops with `Err.Cancelled` when the task is asked to stop.
coro fn aukio::accept(listener: aukio::TcpListener) -> aukio::Accepted yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return aukio::Accepted { aukio::Err.Cancelled, aukio::TcpStream {} }; }
        if aukio::detail_budget_spent() {
            let e = aukio::yield_now();
            if e != aukio::Err.Ok { return aukio::Accepted { e, aukio::TcpStream {} }; }
            if !aukio::detail_source_live(listener.source) { return aukio::Accepted { aukio::Err.Closed, aukio::TcpStream {} }; }
        }
        let i = aukio::detail_source_check(listener.source);
        var a = aukio::Accepted { aukio::Err.Again, aukio::TcpStream {} };
        if aukio::detail_sources[i].kind == aukio::detail_SOURCE_SIMLISTEN {
            a = aukio::detail_sim_try_accept(listener.source);
        } else {
            a = aukio::detail_sock_try_accept(listener.source);
        }
        if a.err != aukio::Err.Again {
            aukio::detail_spend();
            return a;
        }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Readable { listener.source });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Accepted { aukio::Err.Cancelled, aukio::TcpStream {} }; }
        // The listener was closed by another task while this one waited.
        if !aukio::detail_source_live(listener.source) { return aukio::Accepted { aukio::Err.Closed, aukio::TcpStream {} }; }
    }
}

// Connects the stream made by `aukio::tcp_socket` to `addr`, waiting until the connection is made. `Err.Refused` when
// nothing listens there, `Err.TimedOut` when the system gives up, `Err.Cancelled` when the task is asked to stop. To put
// a deadline on it, run it under `aukio::timeout`; the stream is then in an unknown state and must be closed. A stream
// can be connected once.
coro fn aukio::connect(stream: aukio::TcpStream, addr: aukio::Addr) -> aukio::Err yield aukio::Waits resume aukio::Event {
    if aukio::detail_take_cancel() { return aukio::Err.Cancelled; }
    let i = aukio::detail_source_check(stream.source);
    if aukio::detail_sources[i].kind == aukio::detail_SOURCE_PIPE {
        let d = aukio::detail_sim_connect_delay();
        if d > 0 {
            let e = aukio::sleep_ns(d);
            if e != aukio::Err.Ok { return e; }
        }
        return aukio::detail_sim_connect(stream.source, addr);
    }
    let started = aukio::detail_sock_connect_start(stream.source, addr);
    if started != aukio::Err.Again { return started; }
    loop {
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Writable { stream.source });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Err.Cancelled; }
        // The stream was closed by another task while this one waited.
        if !aukio::detail_source_live(stream.source) { return aukio::Err.Closed; }
        let r = aukio::detail_sock_connect_finish(stream.source);
        if r != aukio::Err.Again { return r; }
    }
}

// Reads into `out`, waiting until at least one byte can be read. `n` is 0 with `Err.Ok` at end of file. Stops with
// `Err.Cancelled` when the task is asked to stop, and with `Err.Reset` when the stream failed.
coro fn aukio::read(stream: aukio::TcpStream, out: u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return aukio::Io { 0, aukio::Err.Cancelled }; }
        if aukio::detail_budget_spent() {
            let e = aukio::yield_now();
            if e != aukio::Err.Ok { return aukio::Io { 0, e }; }
            if !aukio::detail_source_live(stream.source) { return aukio::Io { 0, aukio::Err.Closed }; }
        }
        let r = aukio::detail_stream_try_read(stream.source, out);
        if r.err != aukio::Err.Again {
            aukio::detail_spend();
            return r;
        }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Readable { stream.source });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Io { 0, aukio::Err.Cancelled }; }
        // The stream was closed by another task while this one waited.
        if !aukio::detail_source_live(stream.source) { return aukio::Io { 0, aukio::Err.Closed }; }
    }
}

// Waits until a read on `stream` will not have to wait: bytes have arrived, the peer closed its end, or the stream failed.
// It reads nothing, so the caller holds no buffer while it waits and takes one only afterwards: a server with many idle
// connections spends no read buffer on them. `Err.Ok` means a following `aukio::read` finishes at once (it may then report
// the end of the stream or the failure). `Err.TimedOut` after `timeout_ms` milliseconds (a negative value waits for
// ever), `Err.Cancelled` when the task is asked to stop. Only one task may wait to read a stream at a time.
coro fn aukio::wait_readable(stream: aukio::TcpStream, timeout_ms: i64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    var deadline = aukio::NO_DEADLINE;
    if timeout_ms >= 0 { deadline = aukio::detail_after(timeout_ms * 1000000); }
    loop {
        if aukio::detail_take_cancel() { return aukio::Err.Cancelled; }
        let i = aukio::detail_source_check(stream.source);
        if aukio::detail_sources[i].kind == aukio::detail_SOURCE_PIPE {
            let s .= aukio::detail_sources[i];
            if s.ready & (aukio::detail_READABLE | aukio::detail_READ_CLOSED | aukio::detail_FAILED) != 0 { return aukio::Err.Ok; }
        } else if aukio::detail_sock_readable(stream.source) {
            return aukio::Err.Ok;
        }
        if aukio::detail_now_ns >= deadline { return aukio::Err.TimedOut; }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Readable { stream.source });
        w.deadline = deadline;
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Err.Cancelled; }
        // The stream was closed by another task while this one waited.
        if !aukio::detail_source_live(stream.source) { return aukio::Err.Closed; }
        match ev {
            Timeout => { return aukio::Err.TimedOut; },
            _ => {},
        }
    }
}

// Writes some of `data`, waiting until at least one byte can be written. `n` is the number of bytes accepted.
coro fn aukio::write(stream: aukio::TcpStream, data: const u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return aukio::Io { 0, aukio::Err.Cancelled }; }
        if aukio::detail_budget_spent() {
            let e = aukio::yield_now();
            if e != aukio::Err.Ok { return aukio::Io { 0, e }; }
            if !aukio::detail_source_live(stream.source) { return aukio::Io { 0, aukio::Err.Closed }; }
        }
        let r = aukio::detail_stream_try_write(stream.source, data);
        if r.err != aukio::Err.Again {
            aukio::detail_spend();
            return r;
        }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Writable { stream.source });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Io { 0, aukio::Err.Cancelled }; }
        // The stream was closed by another task while this one waited.
        if !aukio::detail_source_live(stream.source) { return aukio::Io { 0, aukio::Err.Closed }; }
    }
}

// Writes all of `data`, waiting as needed. On an error `n` is the number of bytes written before it, so a caller can
// tell a clean failure from a partial write. A timeout or select that drops this call leaves the stream mid-message:
// close such a stream.
coro fn aukio::write_all(stream: aukio::TcpStream, data: const u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    var done = 0;
    while done < data.len {
        let r = aukio::write(stream, data[done..]);
        done += r.n;
        if r.err != aukio::Err.Ok { return aukio::Io { done, r.err }; }
    }
    return aukio::Io { done, aukio::Err.Ok };
}
