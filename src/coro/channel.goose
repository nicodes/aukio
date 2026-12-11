import src.types.types;
import src.core.state;
import src.core.leaf;
import src.sync.sync;
import src.coro.leaves;

// Sends `value`, waiting while the channel is full. Returns false when the channel is closed or the task was asked
// to stop.
coro fn aukio::send<T>(ch: aukio::Channel<T>&, value: T) -> bool yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return false; }
        if aukio::detail_budget_spent() {
            let e = aukio::yield_now();
            if e != aukio::Err.Ok { return false; }
        }
        if ch.closed { return false; }
        if aukio::try_send(ch, value) {
            aukio::detail_spend();
            return true;
        }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.List { aukio::detail_list_of(ch.senders) as u32 });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return false; }
    }
}

// Receives the next value, waiting while the channel is empty. `ok` is false when the channel is closed and drained,
// or the task was asked to stop. The type is explicit (draft 4): `aukio::recv<Job>(jobs)`.
coro fn aukio::recv<T>(ch: aukio::Channel<T>&) -> aukio::Recv<T> yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return aukio::Recv<T> { false, default<T>() }; }
        if aukio::detail_budget_spent() {
            let e = aukio::yield_now();
            if e != aukio::Err.Ok { return aukio::Recv<T> { false, default<T>() }; }
        }
        var value = default<T>();
        if aukio::try_recv(ch, value) {
            aukio::detail_spend();
            return aukio::Recv<T> { true, value };
        }
        if ch.closed { return aukio::Recv<T> { false, default<T>() }; }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.List { aukio::detail_list_of(ch.receivers) as u32 });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Recv<T> { false, default<T>() }; }
    }
}

// Receives the value of a oneshot, waiting until it is sent. `ok` is false when it was closed or the task was asked
// to stop. The value stays in the oneshot, so every receiver gets it.
coro fn aukio::recv_once<T>(o: aukio::Oneshot<T>&) -> aukio::Recv<T> yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::detail_take_cancel() { return aukio::Recv<T> { false, default<T>() }; }
        if o.state == 1 { return aukio::Recv<T> { true, o.value }; }
        if o.state == 3 { return aukio::Recv<T> { false, default<T>() }; }
        var w = aukio::Waits {};
        w.items.push(aukio::Interest.List { aukio::detail_list_of(o.receivers) as u32 });
        let ev = yield w;
        if aukio::detail_is_cancel(ev) { return aukio::Recv<T> { false, default<T>() }; }
    }
}

// Waits for a permit from `aukio::notify_one` (taking it at once when one is stored) or a wake from `notify_all`.
// Check your condition, then wait, with no wait in between, as with Tokio's `Notify`. Returns `Err.Cancelled` when
// the task was asked to stop first.
coro fn aukio::notified(n: aukio::Notify&) -> aukio::Err yield aukio::Waits resume aukio::Event {
    if aukio::detail_take_cancel() { return aukio::Err.Cancelled; }
    let list = aukio::detail_list_of(n.list);
    aukio::detail_lists[list as i64].sticky = true;
    if aukio::detail_lists[list as i64].permit {
        aukio::detail_lists[list as i64].permit = false;
        return aukio::Err.Ok;
    }
    var w = aukio::Waits {};
    w.items.push(aukio::Interest.List { list as u32 });
    let ev = yield w;
    return if aukio::detail_is_cancel(ev) { aukio::Err.Cancelled } else { aukio::Err.Ok };
}
