namespace aukio;

// A bounded FIFO between tasks. Construct it with its capacity: `aukio::Channel<Job> { cap: 64 }`.
struct Channel<T> { cap: i64, head: i64 = 0, closed: bool = false, items: T[>..] = [] }

// Number of values waiting in the channel.
fn channel_len<T>(ch: Channel<T>&) -> i64 { return ch.items.len - ch.head; }

// Closes the channel: receivers drain what is left, then see it closed.
fn close_channel<T>(ch: Channel<T>&) { ch.closed = true; }
