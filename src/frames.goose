// Layout anchors (draft 2). A global that holds a coroutine's frame makes the
// compiler lay that frame out, and everything it calls, while it checks the globals, before the order-dependent
// step that fails when a coroutine calls one declared after it. One anchor per non-generic coroutine, written as
// `var aukio_anchor_<name>: aukio_<name>[..1] = [];`; the lint task checks that none is missing. Generic
// coroutines need none: they are laid out where they are instantiated.
import .coro.leaves;
import .coro.compound;
import .coro.channel;
import .coro.net;
import .coro.source;

var aukio_anchor_yield_now:     aukio_yield_now[..1]     = [];
var aukio_anchor_sleep_until:   aukio_sleep_until[..1]   = [];
var aukio_anchor_sleep_ns:      aukio_sleep_ns[..1]      = [];
var aukio_anchor_sleep:         aukio_sleep[..1]         = [];
var aukio_anchor_tick:          aukio_tick[..1]          = [];
var aukio_anchor_join_token:    aukio_join_token[..1]    = [];
var aukio_anchor_notified:      aukio_notified[..1]      = [];
var aukio_anchor_accept:        aukio_accept[..1]        = [];
var aukio_anchor_connect:       aukio_connect[..1]       = [];
var aukio_anchor_read:          aukio_read[..1]          = [];
var aukio_anchor_wait_readable: aukio_wait_readable[..1] = [];
var aukio_anchor_write:         aukio_write[..1]         = [];
var aukio_anchor_write_all:     aukio_write_all[..1]     = [];
var aukio_anchor_readable:      aukio_readable[..1]      = [];
var aukio_anchor_writable:      aukio_writable[..1]      = [];
var aukio_anchor_resized:       aukio_resized[..1]       = [];
var aukio_anchor_signal:        aukio_signal[..1]        = [];
