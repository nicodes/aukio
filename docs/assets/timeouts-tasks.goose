// tasks.goose
struct Conn { id: i64 }
var conns: Conn[>..] = [];

// Stand-in for a protocol reply: takes `ms` milliseconds and returns `v`.
coro fn read_reply(c: Conn&<u32 in conns>) -> i64 yield aukio::Waits resume aukio::Event {
    aukio::sleep(c.id * 30);
    return c.id;
}

coro fn fetch_with_deadline(c: Conn&<u32 in conns>) -> bool yield aukio::Waits resume aukio::Event {
    // Run read_reply, but stop it after 2 seconds. Stopping it loses no memory,
    // because everything lasting lives in `c`, outside the frame.
    let t = aukio::timeout(2000, read_reply { c });
    if !t.finished { print("timed out"); return false; }
    print("reply length ", result(t.child));
    return true;
}

coro fn first_of(a: Conn&<u32 in conns>, b: Conn&<u32 in conns>) yield aukio::Waits resume aukio::Event {
    // Resume both children; whichever finishes first wins, and the other is dropped.
    let s = aukio::select2(read_reply { a }, read_reply { b });
    print("first reply from ", if s.which == 0 { "a" } else { "b" });
}

root struct Tasks { fetches: aukio::Cell<fetch_with_deadline>[>..] = [], firsts: aukio::Cell<first_of>[>..] = [] }
var tasks: Tasks = Tasks { .. };
