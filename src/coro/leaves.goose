// Coroutines are top-level `aukio_*` functions, not `aukio::*`: a coroutine inside a namespace generates C that
// does not compile (draft 1 in the project's upstream notes). If Goose fixes it, `aukio_x` becomes `aukio::x`.
import src.types.types;
import src.core.clock;

// Waits for `ms` milliseconds of runtime clock.
coro fn aukio_sleep(ms: i64) yield aukio::Waits resume aukio::Event {
    let ev = yield aukio::Waits { deadline: aukio::detail_now_ns + ms * 1000000 };
}

// Lets every other ready task run once before this one continues.
coro fn aukio_yield_now() yield aukio::Waits resume aukio::Event {
    let ev = yield aukio::Waits { deadline: aukio::detail_now_ns };
}
