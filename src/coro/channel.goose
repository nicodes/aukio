import src.types.types;
import src.core.channel;
import src.coro.leaves;

// Sends `value`, waiting while the channel is full. Returns false when the channel is closed.
coro fn aukio_send<T>(ch: aukio::Channel<T>&, value: T) -> bool yield aukio::Waits resume aukio::Event {
    loop {
        if ch.closed { return false; }
        if aukio::channel_len(ch) < ch.cap {
            ch.items.push(value);
            return true;
        }
        aukio_yield_now();
    }
}

// Receives the next value, waiting while the channel is empty. The type is explicit (draft 4).
coro fn aukio_recv<T>(ch: aukio::Channel<T>&) -> aukio::Recv<T> yield aukio::Waits resume aukio::Event {
    loop {
        if aukio::channel_len(ch) > 0 {
            let value = ch.items[ch.head];
            ch.head += 1;
            return aukio::Recv<T> { true, value };
        }
        if ch.closed { return aukio::Recv<T> { false, default<T>() }; }
        aukio_yield_now();
    }
}
