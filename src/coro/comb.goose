import src.types.types;
import src.time.clock;
import src.time.interval;
import src.core.state;
import src.core.leaf;

// Combinators run child coroutines inside their own frame and merge what the children wait for into one `Waits`.
// Children are taken as `var` parameters and resumed in place; the finished frames are handed back, so read a child's
// result with Goose's `result(...)`. A nested combinator is written as a frame literal,
// `aukio::timeout(1000, aukio::select2 { a, b })`, not as a call (draft 19). A loser is dropped the way `kill` drops a
// task: nothing it registered survives, and nothing it holds in its frame needs freeing. Children together may wait on
// at most eight interests.

// Runs `child` but stops it when `ms` milliseconds have passed. Hands the child frame back with the verdict.
coro fn aukio::timeout<T>(ms: i64, var child: T) -> aukio::Timed<T> yield aukio::Waits resume aukio::Event {
    var w0, more = resume(child, aukio::Event.Start);
    guard more else { return aukio::Timed<T> { child, true }; }
    // The limit is read once the child has first yielded: a child that finishes at once (a read that finds data) costs
    // no clock read. The child's synchronous start is counted against the child, not the limit.
    let limit = if ms >= 9223372036854 { aukio::NO_DEADLINE } else { aukio::detail_after(ms * 1000000) };
    loop {
        var w = w0;
        if limit < w.deadline { w.deadline = limit; }
        let ev = yield w;
        let ce, ok = aukio::detail_child_event(ev, 0, w0.items.len, w0.deadline);
        if ok {
            w0, more = resume(child, ce);
            guard more else { return aukio::Timed<T> { child, true }; }
        }
        if aukio::detail_now_ns >= limit { return aukio::Timed<T> { child, false }; }
    }
}

// Runs two children until one finishes. Hands both frames back with the winner's number (0 or 1). The other child is
// dropped.
coro fn aukio::select2<A, B>(var a: A, var b: B) -> aukio::Sel2<A, B> yield aukio::Waits resume aukio::Event {
    var wa, ma = resume(a, aukio::Event.Start);
    guard ma else { return aukio::Sel2<A, B> { 0, a, b }; }
    var wb, mb = resume(b, aukio::Event.Start);
    guard mb else { return aukio::Sel2<A, B> { 1, a, b }; }
    loop {
        var w = aukio::Waits {};
        let na = aukio::detail_concat(w, wa, "aukio::select2: the children wait on more than 8 interests together; nest the selects");
        aukio::detail_concat(w, wb, "aukio::select2: the children wait on more than 8 interests together; nest the selects");
        w.deadline = if wa.deadline < wb.deadline { wa.deadline } else { wb.deadline };
        let ev = yield w;
        let ea, oka = aukio::detail_child_event(ev, 0, na, wa.deadline);
        let eb, okb = aukio::detail_child_event(ev, na, wb.items.len, wb.deadline);
        if oka {
            wa, ma = resume(a, ea);
            guard ma else { return aukio::Sel2<A, B> { 0, a, b }; }
        }
        if okb {
            wb, mb = resume(b, eb);
            guard mb else { return aukio::Sel2<A, B> { 1, a, b }; }
        }
    }
}

// Runs three children until one finishes. Hands the frames back with the winner's number (0, 1 or 2).
coro fn aukio::select3<A, B, C>(var a: A, var b: B, var c: C) -> aukio::Sel3<A, B, C> yield aukio::Waits resume aukio::Event {
    var wa, ma = resume(a, aukio::Event.Start);
    guard ma else { return aukio::Sel3<A, B, C> { 0, a, b, c }; }
    var wb, mb = resume(b, aukio::Event.Start);
    guard mb else { return aukio::Sel3<A, B, C> { 1, a, b, c }; }
    var wc, mc = resume(c, aukio::Event.Start);
    guard mc else { return aukio::Sel3<A, B, C> { 2, a, b, c }; }
    loop {
        var w = aukio::Waits {};
        let na = aukio::detail_concat(w, wa, "aukio::select3: the children wait on more than 8 interests together; nest the selects");
        let nb = aukio::detail_concat(w, wb, "aukio::select3: the children wait on more than 8 interests together; nest the selects");
        aukio::detail_concat(w, wc, "aukio::select3: the children wait on more than 8 interests together; nest the selects");
        w.deadline = wa.deadline;
        if wb.deadline < w.deadline { w.deadline = wb.deadline; }
        if wc.deadline < w.deadline { w.deadline = wc.deadline; }
        let ev = yield w;
        let ea, oka = aukio::detail_child_event(ev, 0, na, wa.deadline);
        let eb, okb = aukio::detail_child_event(ev, na, nb, wb.deadline);
        let ec, okc = aukio::detail_child_event(ev, na + nb, wc.items.len, wc.deadline);
        if oka {
            wa, ma = resume(a, ea);
            guard ma else { return aukio::Sel3<A, B, C> { 0, a, b, c }; }
        }
        if okb {
            wb, mb = resume(b, eb);
            guard mb else { return aukio::Sel3<A, B, C> { 1, a, b, c }; }
        }
        if okc {
            wc, mc = resume(c, ec);
            guard mc else { return aukio::Sel3<A, B, C> { 2, a, b, c }; }
        }
    }
}

// Runs two children to completion and hands both finished frames back.
coro fn aukio::join2<A, B>(var a: A, var b: B) -> aukio::Join2<A, B> yield aukio::Waits resume aukio::Event {
    var wa, ma = resume(a, aukio::Event.Start);
    var wb, mb = resume(b, aukio::Event.Start);
    loop {
        if !ma && !mb { return aukio::Join2<A, B> { a, b }; }
        var w = aukio::Waits {};
        var na = 0;
        if ma {
            na = aukio::detail_concat(w, wa, "aukio::join2: the children wait on more than 8 interests together; nest the joins");
            w.deadline = wa.deadline;
        }
        if mb {
            aukio::detail_concat(w, wb, "aukio::join2: the children wait on more than 8 interests together; nest the joins");
            if wb.deadline < w.deadline { w.deadline = wb.deadline; }
        }
        let ev = yield w;
        if ma {
            let ea, oka = aukio::detail_child_event(ev, 0, na, wa.deadline);
            if oka { wa, ma = resume(a, ea); }
        }
        if mb {
            let eb, okb = aukio::detail_child_event(ev, na, wb.items.len, wb.deadline);
            if okb { wb, mb = resume(b, eb); }
        }
    }
}

// Runs three children to completion and hands the finished frames back.
coro fn aukio::join3<A, B, C>(var a: A, var b: B, var c: C) -> aukio::Join3<A, B, C> yield aukio::Waits resume aukio::Event {
    var wa, ma = resume(a, aukio::Event.Start);
    var wb, mb = resume(b, aukio::Event.Start);
    var wc, mc = resume(c, aukio::Event.Start);
    loop {
        if !ma && !mb && !mc { return aukio::Join3<A, B, C> { a, b, c }; }
        var w = aukio::Waits {};
        var na = 0;
        var nb = 0;
        if ma {
            na = aukio::detail_concat(w, wa, "aukio::join3: the children wait on more than 8 interests together; nest the joins");
            w.deadline = wa.deadline;
        }
        if mb {
            nb = aukio::detail_concat(w, wb, "aukio::join3: the children wait on more than 8 interests together; nest the joins");
            if wb.deadline < w.deadline { w.deadline = wb.deadline; }
        }
        if mc {
            aukio::detail_concat(w, wc, "aukio::join3: the children wait on more than 8 interests together; nest the joins");
            if wc.deadline < w.deadline { w.deadline = wc.deadline; }
        }
        let ev = yield w;
        if ma {
            let ea, oka = aukio::detail_child_event(ev, 0, na, wa.deadline);
            if oka { wa, ma = resume(a, ea); }
        }
        if mb {
            let eb, okb = aukio::detail_child_event(ev, na, nb, wb.deadline);
            if okb { wb, mb = resume(b, eb); }
        }
        if mc {
            let ec, okc = aukio::detail_child_event(ev, na + nb, wc.items.len, wc.deadline);
            if okc { wc, mc = resume(c, ec); }
        }
    }
}
