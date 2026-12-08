import src.types.types;
import src.core.clock;

// Runs `child` but stops it when `ms` milliseconds have passed. Hands the child frame back with the verdict.
// A nested combinator is written as a frame literal, `aukio_timeout(1000, aukio_select2 { a, b })` (draft 19).
coro fn aukio_timeout<T>(ms: i64, var child: T) -> aukio::Timed<T> yield aukio::Waits resume aukio::Event {
    let deadline = aukio::detail_now_ns + ms * 1000000;
    var ev = aukio::Event.Start;
    loop {
        let w, more = resume(child, ev);
        guard more else { return aukio::Timed<T> { child, true }; }
        var asked = w;
        if deadline < asked.deadline { asked.deadline = deadline; }
        ev = yield asked;
        if ev == aukio::Event.Timeout && aukio::detail_now_ns >= deadline { return aukio::Timed<T> { child, false }; }
    }
}

// Runs two children until one finishes. Hands both frames back with the winner's number.
coro fn aukio_select2<A, B>(var a: A, var b: B) -> aukio::Sel2<A, B> yield aukio::Waits resume aukio::Event {
    var wa, ma = resume(a, aukio::Event.Start);
    guard ma else { return aukio::Sel2<A, B> { 0, a, b }; }
    var wb, mb = resume(b, aukio::Event.Start);
    guard mb else { return aukio::Sel2<A, B> { 1, a, b }; }
    loop {
        var w = aukio::Waits {};
        w.deadline = if wa.deadline < wb.deadline { wa.deadline } else { wb.deadline };
        let ev = yield w;
        if aukio::detail_now_ns >= wa.deadline { wa, ma = resume(a, ev); guard ma else { return aukio::Sel2<A, B> { 0, a, b }; } }
        if aukio::detail_now_ns >= wb.deadline { wb, mb = resume(b, ev); guard mb else { return aukio::Sel2<A, B> { 1, a, b }; } }
    }
}
