coro fn get_user(id: i64) -> i64 yield aukio::Waits resume aukio::Event {
    aukio::sleep(1);
    let t = aukio::timeout(50, aukio::select2 { aukio::sleep { 1 }, aukio::sleep { 9 } });
    let a = lib_accept(id);
    return a + 100 + result(t.child).which;
}

root struct Tasks {
    conns:    aukio::Cell<lib_conn<Tasks>>[>..] = [],
    get_user: aukio::Cell<get_user>[>..]        = [],
}
fn route(t: Tasks&, ms: i64) { aukio::spawn(t, get_user { ms }); }
var tasks: Tasks = Tasks { .. };
