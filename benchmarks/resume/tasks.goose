// tasks.goose: task kinds of growing frame size that only yield, so a resume costs the scheduler and the frame copy-free
// switch and nothing else. The padding is written after every yield, so the compiler keeps it in the frame.
let SPINS: i64 = 100;

coro fn spin_a() -> i64 yield aukio::Waits resume aukio::Event {
    var ballast: u8[16] = [0; 16];
    for i in SPINS { aukio::yield_now(); ballast[i % 16] += 1; }
    return ballast[0];
}

coro fn spin_b() -> i64 yield aukio::Waits resume aukio::Event {
    var ballast: u8[128] = [0; 128];
    for i in SPINS { aukio::yield_now(); ballast[i % 128] += 1; }
    return ballast[0];
}

coro fn spin_c() -> i64 yield aukio::Waits resume aukio::Event {
    var ballast: u8[1024] = [0; 1024];
    for i in SPINS { aukio::yield_now(); ballast[i % 1024] += 1; }
    return ballast[0];
}

coro fn spin_d() -> i64 yield aukio::Waits resume aukio::Event {
    var ballast: u8[4096] = [0; 4096];
    for i in SPINS { aukio::yield_now(); ballast[i % 4096] += 1; }
    return ballast[0];
}

coro fn spin_e() -> i64 yield aukio::Waits resume aukio::Event {
    var ballast: u8[16384] = [0; 16384];
    for i in SPINS { aukio::yield_now(); ballast[i % 16384] += 1; }
    return ballast[0];
}

// The same spinner inside one, two and three nested combinators: the frame grows by the children's frames, and every
// resume passes through each level.
coro fn nest_1() -> bool yield aukio::Waits resume aukio::Event {
    let t = aukio::timeout(1000000, spin_a {});
    return t.finished;
}

coro fn nest_2() -> i64 yield aukio::Waits resume aukio::Event {
    let t = aukio::timeout(1000000, aukio::select2 { spin_a {}, spin_a {} });
    return result(t.child).which;
}

coro fn nest_3() -> i64 yield aukio::Waits resume aukio::Event {
    let t = aukio::timeout(1000000, aukio::select2 { aukio::timeout { 1000000, spin_a {} }, spin_a {} });
    return result(t.child).which;
}

root struct Tasks {
    a:  aukio::Cell<spin_a>[>..] = [],
    b:  aukio::Cell<spin_b>[>..] = [],
    c:  aukio::Cell<spin_c>[>..] = [],
    d:  aukio::Cell<spin_d>[>..] = [],
    e:  aukio::Cell<spin_e>[>..] = [],
    n1: aukio::Cell<nest_1>[>..] = [],
    n2: aukio::Cell<nest_2>[>..] = [],
    n3: aukio::Cell<nest_3>[>..] = [],
}
var tasks: Tasks = Tasks { .. };
