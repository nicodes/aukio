namespace aukio;
import src.types.types;
import src.core.state;

// Single-thread synchronization primitives. Each is an app-placed struct whose wait list is created on first use;
// the list lives in the runtime's table, so waking, cancelling and killing never need the struct itself. They must
// not be copied while tasks wait on them.

// A bounded FIFO between tasks. Build it with its capacity, `aukio::channel<Job>(64)`: the ring is a limited array,
// so a channel can be a global, a field of a pool element or part of a root struct. `T` must be a flat value.
struct Channel<T> {
    ring:      T[..] = [..0],
    head:      i64   = 0,
    len:       i64   = 0,
    closed:    bool  = false,
    receivers: u32   = 0,
    senders:   u32   = 0,
}

// Creates a channel that holds up to `cap` values.
fn channel<T>(cap: i64) -> Channel<T> {
    detail_require(cap > 0, "aukio::channel: the capacity must be positive");
    var ch = Channel<T> { ring: [..cap], .. };
    ch.ring.resize(cap, default<T>());
    return ch;
}

// The list id a channel side waits on, created on first use.
fn detail_list_of(slot: u32&) -> i32 {
    if slot == 0 { slot = detail_list_new() as u32; }
    return slot as i32;
}

// Sends `value` unless the channel is full or closed, and wakes one receiver. Never waits and does not spend the
// operation budget: a loop over it must yield (`aukio::yield_now`) itself.
fn try_send<T>(ch: Channel<T>&, value: T) -> bool {
    if ch.closed || ch.len >= ch.ring.cap { return false; }
    ch.ring[(ch.head + ch.len) % ch.ring.cap] = value;
    ch.len += 1;
    detail_list_wake_one(ch.receivers as i32);
    return true;
}

// Takes the oldest value into `out` and wakes one sender; false when the channel is empty. Never waits and does not
// spend the operation budget.
fn try_recv<T>(ch: Channel<T>&, out: T&) -> bool {
    if ch.len == 0 { return false; }
    out = ch.ring[ch.head];
    ch.head = (ch.head + 1) % ch.ring.cap;
    ch.len -= 1;
    detail_list_wake_one(ch.senders as i32);
    return true;
}

// Number of values waiting in the channel.
fn len<T>(ch: Channel<T>&) -> i64 { return ch.len; }

// Closes the channel: receivers drain what is left, then see it closed; waiting senders see it closed too.
fn close_channel<T>(ch: Channel<T>&) {
    ch.closed = true;
    detail_list_wake_all(ch.receivers as i32);
    detail_list_wake_all(ch.senders as i32);
}

// A slot for one value, sent once. Create it with `aukio::Oneshot<T> { .. }`.
struct Oneshot<T> { value: T, state: u8 = 0, receivers: u32 = 0 }

// Stores the value and wakes the receivers. False when a value was already sent or the oneshot was closed.
fn send_once<T>(o: Oneshot<T>&, value: T) -> bool {
    if o.state != 0 { return false; }
    o.value = value;
    o.state = 1;
    detail_list_wake_all(o.receivers as i32);
    return true;
}

// Closes a oneshot that will never be sent to: a waiting receiver sees it closed.
fn close_once<T>(o: Oneshot<T>&) {
    if o.state == 0 {
        o.state = 3;
        detail_list_wake_all(o.receivers as i32);
    }
}

// A wake-up for one task, as Tokio's `Notify`: `notify_one` stores one permit when nobody waits, and repeated calls do
// not stack. Create it with `aukio::Notify {}`.
struct Notify { list: u32 = 0 }

// Wakes the first waiter, or stores a permit for the next `aukio::notified`.
fn notify_one(n: Notify&) {
    let list = detail_list_of(n.list);
    detail_lists[list as i64].sticky = true;
    if !detail_list_wake_one(list) { detail_lists[list as i64].permit = true; }
}

// Wakes every task waiting now and stores nothing.
fn notify_all(n: Notify&) {
    let list = detail_list_of(n.list);
    detail_list_wake_all(list);
}
