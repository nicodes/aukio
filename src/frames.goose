// Layout anchors (draft 2 in the project's upstream notes). A global that holds a coroutine's frame makes the
// compiler lay that frame out, and everything it calls, while it checks the globals, before the order-dependent
// step that fails when a coroutine calls one declared after it. One anchor per non-generic coroutine, written as
// `var aukio_anchor_<name>: aukio_<name>[..1] = [];`; the lint task checks that none is missing. Generic
// coroutines need none: they are laid out where they are instantiated.
import .coro.leaves;
import .coro.net;

var aukio_anchor_sleep:     aukio_sleep[..1]     = [];
var aukio_anchor_yield_now: aukio_yield_now[..1] = [];
var aukio_anchor_accept:    aukio_accept[..1]    = [];
var aukio_anchor_read:      aukio_read[..1]      = [];
var aukio_anchor_write_all: aukio_write_all[..1] = [];
