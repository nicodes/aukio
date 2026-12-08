// Coroutines are top-level `aukio_*` functions, not `aukio::*`: a coroutine inside a namespace generates C that
// does not compile (draft 1). If Goose fixes it, `aukio_x` becomes `aukio::x`.
//
// Every task kind needs a reachable yield (draft 28); the leaves below all have one.
import src.types.types;
import src.time.clock;
import src.time.interval;
import src.core.state;
import src.core.leaf;

// Lets every other ready task run once before this one continues. Returns `Err.Cancelled` when the task was asked to
// stop, `Err.Ok` otherwise.
coro fn aukio_yield_now() -> aukio::Err yield aukio::Waits resume aukio::Event {
    if aukio::detail_take_cancel() { return aukio::Err.Cancelled; }
    var w = aukio::Waits {};
    w.items.push(aukio::Interest.Now);
    let ev = yield w;
    return if aukio::detail_is_cancel(ev) { aukio::Err.Cancelled } else { aukio::Err.Ok };
}

// Waits until the runtime clock reads `t` nanoseconds. Returns `Err.Cancelled` when the task was asked to stop first.
coro fn aukio_sleep_until(t: i64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    if aukio::detail_take_cancel() { return aukio::Err.Cancelled; }
    loop {
        var w = aukio::Waits {};
        w.deadline = t;
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Err.Cancelled; }
        if aukio::detail_now_ns >= t { return aukio::Err.Ok; }
    }
}

// Waits for `ns` nanoseconds of runtime clock.
coro fn aukio_sleep_ns(ns: i64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio_sleep_until(aukio::detail_after(ns));
}

// Waits for `ms` milliseconds of runtime clock. Returns `Err.Cancelled` when the task was asked to stop first.
coro fn aukio_sleep(ms: i64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    if ms >= 9223372036854 { return aukio_sleep_until(aukio::NO_DEADLINE); }
    return aukio_sleep_until(aukio::detail_after(ms * 1000000));
}
