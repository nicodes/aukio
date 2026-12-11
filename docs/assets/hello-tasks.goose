// tasks.goose: the app's coroutines.
coro fn greet(name: const u8[:], times: i64) -> i64 yield aukio::Waits resume aukio::Event {
    for i in times {
        print("hello ", name, " ", i);
        aukio::sleep(100);                        // awaits: no keyword, just a coroutine call
    }
    return times;
}

// The app declares its task kinds once: one array per coroutine type.
root struct Tasks { greets: aukio::Cell<greet>[>..] = [] }
var tasks: Tasks = Tasks { .. };
