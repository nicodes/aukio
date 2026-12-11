// The pre-namespace coroutine names, kept for one release as thin wrappers (a coroutine inside a namespace used to
// generate invalid C, draft 1; Goose 53f6ea2a fixed that). Each forwards to its `aukio::` coroutine, and a call from
// another coroutine, or a frame literal, warns with the new name. They are removed in the next minor release.
import src.types.types;
import src.core.state;
import src.coro.leaves;
import src.coro.compound;
import src.coro.channel;
import src.coro.net;
import src.coro.comb;
import src.coro.source;

// Deprecated: use `aukio::send`, which takes the same arguments and returns the same result.
deprecated "use aukio::send" coro fn aukio_send<T>(ch: aukio::Channel<T>&, value: T) -> bool yield aukio::Waits resume aukio::Event {
    return aukio::send(ch, value);
}

// Deprecated: use `aukio::recv`, which takes the same arguments and returns the same result.
deprecated "use aukio::recv" coro fn aukio_recv<T>(ch: aukio::Channel<T>&) -> aukio::Recv<T> yield aukio::Waits resume aukio::Event {
    return aukio::recv(ch);
}

// Deprecated: use `aukio::recv_once`, which takes the same arguments and returns the same result.
deprecated "use aukio::recv_once" coro fn aukio_recv_once<T>(o: aukio::Oneshot<T>&) -> aukio::Recv<T> yield aukio::Waits resume aukio::Event {
    return aukio::recv_once(o);
}

// Deprecated: use `aukio::notified`, which takes the same arguments and returns the same result.
deprecated "use aukio::notified" coro fn aukio_notified(n: aukio::Notify&) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::notified(n);
}

// Deprecated: use `aukio::timeout`, which takes the same arguments and returns the same result.
deprecated "use aukio::timeout" coro fn aukio_timeout<T>(ms: i64, var child: T) -> aukio::Timed<T> yield aukio::Waits resume aukio::Event {
    return aukio::timeout(ms, child);
}

// Deprecated: use `aukio::select2`, which takes the same arguments and returns the same result.
deprecated "use aukio::select2" coro fn aukio_select2<A, B>(var a: A, var b: B) -> aukio::Sel2<A, B> yield aukio::Waits resume aukio::Event {
    return aukio::select2(a, b);
}

// Deprecated: use `aukio::select3`, which takes the same arguments and returns the same result.
deprecated "use aukio::select3" coro fn aukio_select3<A, B, C>(var a: A, var b: B, var c: C) -> aukio::Sel3<A, B, C> yield aukio::Waits resume aukio::Event {
    return aukio::select3(a, b, c);
}

// Deprecated: use `aukio::join2`, which takes the same arguments and returns the same result.
deprecated "use aukio::join2" coro fn aukio_join2<A, B>(var a: A, var b: B) -> aukio::Join2<A, B> yield aukio::Waits resume aukio::Event {
    return aukio::join2(a, b);
}

// Deprecated: use `aukio::join3`, which takes the same arguments and returns the same result.
deprecated "use aukio::join3" coro fn aukio_join3<A, B, C>(var a: A, var b: B, var c: C) -> aukio::Join3<A, B, C> yield aukio::Waits resume aukio::Event {
    return aukio::join3(a, b, c);
}

// Deprecated: use `aukio::tick`, which takes the same arguments and returns the same result.
deprecated "use aukio::tick" coro fn aukio_tick(next: i64, period: i64, policy: aukio::Missed) -> i64 yield aukio::Waits resume aukio::Event {
    return aukio::tick(next, period, policy);
}

// Deprecated: use `aukio::join_token`, which takes the same arguments and returns the same result.
deprecated "use aukio::join_token" coro fn aukio_join_token(token: u64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::join_token(token);
}

// Deprecated: use `aukio::join`, which takes the same arguments and returns the same result.
deprecated "use aukio::join" coro fn aukio_join<TT, T>(tasks: TT&, h: aukio::Handle<T>) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::join(tasks, h);
}

// Deprecated: use `aukio::yield_now`, which takes the same arguments and returns the same result.
deprecated "use aukio::yield_now" coro fn aukio_yield_now() -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::yield_now();
}

// Deprecated: use `aukio::sleep_until`, which takes the same arguments and returns the same result.
deprecated "use aukio::sleep_until" coro fn aukio_sleep_until(t: i64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::sleep_until(t);
}

// Deprecated: use `aukio::sleep_ns`, which takes the same arguments and returns the same result.
deprecated "use aukio::sleep_ns" coro fn aukio_sleep_ns(ns: i64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::sleep_ns(ns);
}

// Deprecated: use `aukio::sleep`, which takes the same arguments and returns the same result.
deprecated "use aukio::sleep" coro fn aukio_sleep(ms: i64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::sleep(ms);
}

// Deprecated: use `aukio::accept`, which takes the same arguments and returns the same result.
deprecated "use aukio::accept" coro fn aukio_accept(listener: aukio::TcpListener) -> aukio::Accepted yield aukio::Waits resume aukio::Event {
    return aukio::accept(listener);
}

// Deprecated: use `aukio::connect`, which takes the same arguments and returns the same result.
deprecated "use aukio::connect" coro fn aukio_connect(stream: aukio::TcpStream, addr: aukio::Addr) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::connect(stream, addr);
}

// Deprecated: use `aukio::read`, which takes the same arguments and returns the same result.
deprecated "use aukio::read" coro fn aukio_read(stream: aukio::TcpStream, out: u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    return aukio::read(stream, out);
}

// Deprecated: use `aukio::wait_readable`, which takes the same arguments and returns the same result.
deprecated "use aukio::wait_readable" coro fn aukio_wait_readable(stream: aukio::TcpStream, timeout_ms: i64) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::wait_readable(stream, timeout_ms);
}

// Deprecated: use `aukio::write`, which takes the same arguments and returns the same result.
deprecated "use aukio::write" coro fn aukio_write(stream: aukio::TcpStream, data: const u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    return aukio::write(stream, data);
}

// Deprecated: use `aukio::write_all`, which takes the same arguments and returns the same result.
deprecated "use aukio::write_all" coro fn aukio_write_all(stream: aukio::TcpStream, data: const u8[:]) -> aukio::Io yield aukio::Waits resume aukio::Event {
    return aukio::write_all(stream, data);
}

// Deprecated: use `aukio::readable`, which takes the same arguments and returns the same result.
deprecated "use aukio::readable" coro fn aukio_readable(src: aukio::Source) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::readable(src);
}

// Deprecated: use `aukio::writable`, which takes the same arguments and returns the same result.
deprecated "use aukio::writable" coro fn aukio_writable(src: aukio::Source) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::writable(src);
}

// Deprecated: use `aukio::resized`, which takes the same arguments and returns the same result.
deprecated "use aukio::resized" coro fn aukio_resized() -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::resized();
}

// Deprecated: use `aukio::signal`, which takes the same arguments and returns the same result.
deprecated "use aukio::signal" coro fn aukio_signal(signo: i32) -> aukio::Err yield aukio::Waits resume aukio::Event {
    return aukio::signal(signo);
}
