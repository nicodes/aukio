// A connection handler kind: generic over the application's task table, which it routes new work into.
coro fn lib_conn<TT>(tasks: TT&, ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    aukio::sleep(ms);
    let t = aukio::timeout(1000, aukio::select2 { aukio::sleep { 5 }, aukio::sleep { 50 } });
    tasks.route(ms);
    return ms * 2 + result(t.child).which;
}

// A non-generic coroutine that a handler in another package calls: import order must not matter.
coro fn lib_accept(ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    aukio::sleep(ms);
    return ms;
}
