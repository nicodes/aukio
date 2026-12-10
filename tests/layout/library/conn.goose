// A connection handler kind: generic over the application's task table, which it routes new work into.
coro fn lib_conn<TT>(tasks: TT&, ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    aukio_sleep(ms);
    let t = aukio_timeout(1000, aukio_select2 { aukio_sleep { 5 }, aukio_sleep { 50 } });
    tasks.route(ms);
    return ms * 2 + result(t.child).which;
}

// A non-generic coroutine that a handler in another package calls: import order must not matter.
coro fn lib_accept(ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    aukio_sleep(ms);
    return ms;
}
