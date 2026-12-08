namespace aukio;
import src.types.types;
import src.time.clock;

// The deadline `ns` nanoseconds from now, without overflow: a huge sleep never fires.
fn detail_after(ns: i64) -> i64 {
    detail_clock_refresh();
    if ns <= 0 { return detail_now_ns; }
    if ns >= NO_DEADLINE - detail_now_ns { return NO_DEADLINE; }
    return detail_now_ns + ns;
}

// The time of the tick after the one due at `next`, seen at `now`: `Burst` keeps the original grid and fires missed
// ticks back to back, `Delay` waits a whole period from now, and `Skip` stays on the grid but drops missed ticks.
// Intervals are values because a coroutine frame cannot pass its own local to a callee by reference.
fn next_tick(next: i64, period: i64, now: i64, policy: Missed) -> i64 {
    detail_require(period > 0, "aukio::next_tick: the period must be positive");
    return match policy {
        Burst => next + period,
        Delay => now + period,
        Skip => if now < next + period { next + period } else { next + period * ((now - next) / period + 1) },
    };
}
