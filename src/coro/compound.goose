import src.types.types;
import src.time.clock;
import src.time.interval;
import src.core.state;
import src.core.leaf;
import src.coro.leaves;

// Sleeps until the tick at `next` and returns the time of the following tick, chosen by `policy` (see
// `aukio::next_tick`). Keep the value yourself: `var t = aukio::now(); loop { t = aukio::tick(t, period, aukio::Missed.Skip); }`.
// A cancel request ends the wait early; check `aukio::is_cancelled()` in the loop.
coro fn aukio::tick(next: i64, period: i64, policy: aukio::Missed) -> i64 yield aukio::Waits resume aukio::Event {
    aukio::sleep_until(next);
    return aukio::next_tick(next, period, aukio::detail_now_ns, policy);
}

// Waits for the task with the untyped `token` (from `aukio::token_of`) to finish, whatever its kind. Returns `Err.Ok`
// when it finished, or `Err.Cancelled` when it was killed or this task was asked to stop first.
coro fn aukio::join_token(token: u64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    if aukio::detail_take_cancel() { return aukio::Err.Cancelled; }
    var w = aukio::Waits {};
    w.items.push(aukio::Interest.Task { token });
    let ev = yield w;
    return match ev {
        Cancel => aukio::Err.Cancelled,
        Ready r => if r.readiness == 1 { aukio::Err.Cancelled } else { aukio::Err.Ok },
        _ => aukio::Err.Ok,
    };
}

// Waits for the task `h` to finish. Read its result afterwards with `aukio::take_result`. Several tasks may join one
// task. This generic form only forwards to `aukio::join_token`, which keeps one small frame for every kind.
coro fn aukio::join<TT, T>(tasks: TT&, h: aukio::Handle<T>) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::join_token(aukio::token_of(h));
}
