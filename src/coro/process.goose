// The coroutines of child processes: reading and writing their pipes, and waiting for and stopping them. Every task
// kind needs a reachable yield (draft 28); the leaves below all have one. They are named `read_pipe` and `write_pipe`,
// not overloads of `aukio::read` and `aukio::write`, because overloads only resolve across files at the top level
// (draft 54).
import src.types.types;
import src.time.clock;
import src.core.state;
import src.core.leaf;
import src.io.source;
import src.proc.command;
import src.proc.pipe;
import src.proc.process;
import src.coro.leaves;

// Reads into `out` what the pipe from a child has, waiting until at least one byte arrived. `n` is 0 with `Err.Ok` at
// the end of the stream (the child closed its end or exited). Bytes that `aukio::read_until` read ahead come first.
// Never blocks the runtime: other tasks run while the child is silent. One task may wait to read a pipe at a time.
// `Err.Cancelled` when the task is asked to stop.
coro fn aukio::read_pipe(p: aukio::Pipe, out: u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return aukio::Io { 0, aukio::Err.Cancelled }; }
        if aukio::detail_budget_spent() {
            let e = aukio::yield_now();
            if e != aukio::Err.Ok { return aukio::Io { 0, e }; }
            if !aukio::detail_source_live(p.source) { return aukio::Io { 0, aukio::Err.Closed }; }
        }
        aukio::detail_pipe_index(p);
        let r = aukio::detail_pipe_try_read_any(p.source, out);
        if r.err != aukio::Err.Again {
            aukio::detail_spend();
            return r;
        }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Readable { p.source });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Io { 0, aukio::Err.Cancelled }; }
        // The pipe was closed by another task while this one waited.
        if !aukio::detail_source_live(p.source) { return aukio::Io { 0, aukio::Err.Closed }; }
    }
}

// Reads one message that ends with the byte `delim` into `out`, waiting as needed; see `Line` for what it returns. The
// longest message it takes whole is `out.len` bytes: give a buffer as large as the largest message you accept, up to
// many megabytes (the runtime then keeps a read-ahead buffer that large for this pipe). A longer message comes in
// parts, each with `Err.Invalid`. The bytes of a message that has not fully arrived stay in the pipe's read-ahead, so a
// call stopped by a timeout or a cancel loses nothing and the next call continues it. `Err.Cancelled` when the task is
// asked to stop.
coro fn aukio::read_until(p: aukio::Pipe, delim: u8, out: u8[:]) -> aukio::Line yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return aukio::Line { aukio::Err.Cancelled, 0, false }; }
        if aukio::detail_budget_spent() {
            let e = aukio::yield_now();
            if e != aukio::Err.Ok { return aukio::Line { e, 0, false }; }
            if !aukio::detail_source_live(p.source) { return aukio::Line { aukio::Err.Closed, 0, false }; }
        }
        aukio::detail_pipe_index(p);
        let r = aukio::detail_pipe_try_until(p.source, delim, out);
        if r.err != aukio::Err.Again {
            aukio::detail_spend();
            return r;
        }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Readable { p.source });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Line { aukio::Err.Cancelled, 0, false }; }
        // The pipe was closed by another task while this one waited.
        if !aukio::detail_source_live(p.source) { return aukio::Line { aukio::Err.Closed, 0, false }; }
    }
}

// Reads one line into `out`, as `aukio::read_until` with the delimiter `'\n'`, and drops a carriage return before the
// line feed, so lines from Windows programs read the same. `out.len` is the longest line taken whole.
coro fn aukio::read_line(p: aukio::Pipe, out: u8[:]) -> aukio::Line yield aukio::Waits resume aukio::Event {
    let r = aukio::read_until(p, '\n', out);
    if r.err == aukio::Err.Ok && r.delimited && r.n > 0 && out[r.n - 1] == '\r' { return aukio::Line { r.err, r.n - 1, true }; }
    return r;
}

// Writes some of `data` to the pipe to a child, waiting until at least one byte can be written; `n` is the number of
// bytes accepted. `Err.Closed` once the child closed its end or exited. Never blocks the runtime.
coro fn aukio::write_pipe(p: aukio::Pipe, data: const u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return aukio::Io { 0, aukio::Err.Cancelled }; }
        if aukio::detail_budget_spent() {
            let e = aukio::yield_now();
            if e != aukio::Err.Ok { return aukio::Io { 0, e }; }
            if !aukio::detail_source_live(p.source) { return aukio::Io { 0, aukio::Err.Closed }; }
        }
        aukio::detail_pipe_index(p);
        let r = aukio::detail_pipe_try_write_any(p.source, data);
        if r.err != aukio::Err.Again {
            aukio::detail_spend();
            return r;
        }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Writable { p.source });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Io { 0, aukio::Err.Cancelled }; }
        // The pipe was closed by another task while this one waited.
        if !aukio::detail_source_live(p.source) { return aukio::Io { 0, aukio::Err.Closed }; }
    }
}

// Writes all of `data` to the pipe to a child, waiting while the child reads slowly (the pipe's buffer is full), so a
// fast writer goes at the child's pace without blocking other tasks. On an error `n` is the number of bytes written
// before it. A timeout or cancel that stops it leaves the child mid-message.
coro fn aukio::write_pipe_all(p: aukio::Pipe, data: const u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    var done = 0;
    while done < data.len {
        let r = aukio::write_pipe(p, data[done..]);
        done += r.n;
        if r.err != aukio::Err.Ok { return aukio::Io { done, r.err }; }
    }
    return aukio::Io { done, aukio::Err.Ok };
}

// Waits until the child ends and returns how (see `Exit`). Never blocks the runtime. Several calls return the same
// exit. `Err.Cancelled` when the task is asked to stop; the child keeps running.
coro fn aukio::wait_child(child: aukio::Child) -> aukio::Exit yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return aukio::Exit { aukio::Err.Cancelled, 0, 0 }; }
        let e = aukio::try_wait(child);
        if e.err != aukio::Err.Again { return e; }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Readable { aukio::detail_proc_watch(child) });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Exit { aukio::Err.Cancelled, 0, 0 }; }
    }
}

// Stops the child and returns how it ended: asks it to terminate, waits up to `grace_ms` milliseconds, then kills its
// whole group (or job) and waits for that. A child that already ended just reports its exit. A cancel during the
// stop kills at once and still waits for the exit, so the stop completes in a task's cleanup.
coro fn aukio::stop_child(child: aukio::Child, grace_ms: i64) -> aukio::Exit yield aukio::Waits resume aukio::Event {
    let first = aukio::try_wait(child);
    if first.err != aukio::Err.Again { return first; }
    aukio::terminate_child(child);
    let deadline = aukio::detail_after(grace_ms * 1000000);
    var killed = false;
    loop {
        let e = aukio::try_wait(child);
        if e.err != aukio::Err.Again { return e; }
        if !killed && aukio::detail_now_ns >= deadline {
            aukio::kill_child(child);
            killed = true;
            continue;
        }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.Readable { aukio::detail_proc_watch(child) });
        if !killed { w.deadline = deadline; }
        let ev = yield w;
        if aukio::detail_is_cancel(ev) && !killed {
            aukio::kill_child(child);
            killed = true;
        }
    }
}
