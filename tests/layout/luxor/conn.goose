// Spawns a handler frame into its cell array.
fn luxor_spawn<H>(cells: aukio::Cell<H>[>..]&, ms: i64) {
    cells.push(aukio::Cell<H> { frame: H { ms }, state: 0, deadline: aukio::NO_DEADLINE, detached: false });
}

// A connection handler kind: generic over the application's task table, which it routes new work into.
coro fn luxor_conn<TT>(tasks: TT&, ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    aukio_sleep(ms);
    let t = aukio_timeout(1000, aukio_select2 { aukio_sleep { 5 }, aukio_sleep { 50 } });
    tasks.route(ms);
    return ms * 2 + result(t.child).which;
}

// A non-generic coroutine that a handler in another package calls: it needs a layout anchor.
coro fn luxor_accept(ms: i64) -> i64 yield aukio::Waits resume aukio::Event {
    aukio_sleep(ms);
    return ms;
}
