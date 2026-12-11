import src.types.types;
import src.core.state;
import src.core.leaf;
import src.io.source;
import src.io.os;

// What the wait on a source reports: `Err.Ok` when it can be read or written, or has ended in a way the caller finds
// out by trying (a hangup is readable), `Err.Reset` when the source failed, `Err.Cancelled` when the task was asked
// to stop.
fn detail_source_err(ev: aukio::Event, readiness_mask: u8) -> aukio::Err {
    return match ev {
        Cancel => aukio::Err.Cancelled,
        Ready r => if r.readiness & readiness_mask != 0 || r.readiness & aukio::detail_FAILED == 0 { aukio::Err.Ok } else { aukio::Err.Reset },
        _ => aukio::Err.Ok,
    };
}

// Waits until the watched descriptor or console `src` has data to read. Level triggered: it returns while data is
// still there, however little the caller reads, and the caller does its own reads. One task may wait to read a source
// at a time. Returns `Err.Reset` when the source was removed or failed, and `Err.Cancelled` when the task is asked to
// stop.
coro fn aukio::readable(src: aukio::Source) -> aukio::Err yield aukio::Waits resume aukio::Event {
    if aukio::detail_take_cancel() { return aukio::Err.Cancelled; }
    var w = aukio::Waits {};
    w.items.push(aukio::Interest.Readable { src.source });
    let ev = yield w;
    return detail_source_err(ev, aukio::detail_READABLE | aukio::detail_READ_CLOSED);
}

// Waits until the watched descriptor `src` accepts data. Level triggered, like `aukio::readable`.
coro fn aukio::writable(src: aukio::Source) -> aukio::Err yield aukio::Waits resume aukio::Event {
    if aukio::detail_take_cancel() { return aukio::Err.Cancelled; }
    var w = aukio::Waits {};
    w.items.push(aukio::Interest.Writable { src.source });
    let ev = yield w;
    return detail_source_err(ev, aukio::detail_WRITABLE | aukio::detail_WRITE_CLOSED);
}

// Waits for the terminal to be resized: the window-size signal on Unix, a change of the console's window size on
// Windows. The signal is blocked only while a task waits here, so a resize between two waits is not reported: read
// the size after each wait, and again before the next. One task may wait at a time.
coro fn aukio::resized() -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::readable(aukio::Source { aukio::detail_resize_source() });
}

// Waits for the Unix signal `signo` (for example 2, interrupt, or 15, terminate). The signal is blocked from the
// moment a task starts waiting until the wait ends, so it cannot kill the program meanwhile; with no task waiting it
// has its usual effect. One task may wait for a signal at a time. On Windows it stops the program: console control
// events are not supported yet.
coro fn aukio::signal(signo: i32) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::readable(aukio::Source { aukio::detail_signal_source(signo) });
}
