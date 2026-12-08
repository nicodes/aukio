namespace aukio;
import src.types.types;
import src.core.state;

// Reactor sources: what a task waits on for readiness. A source holds cached readiness bits, one reader and one
// writer. Handles (`TcpStream`, `Source`) carry the source index and its generation, so a stale copy of a closed
// stream aborts instead of reaching a reused slot. The simulation backend's pipe ends keep their bits in the source.
// The operating-system kinds (a watched descriptor, the console, a signal, a resize) keep none: they are level
// triggered and armed only while a task waits, and the operating system's report wakes that task directly.

let detail_SOURCE_PIPE:    u8 = 1;
let detail_SOURCE_WATCH:   u8 = 2;
let detail_SOURCE_CONSOLE: u8 = 3;
let detail_SOURCE_SIGNAL:  u8 = 4;
let detail_SOURCE_RESIZE:  u8 = 5;

// A descriptor or event the application watches for readiness; made by `aukio::watch_fd` or `aukio::watch_console`
// and passed to `aukio_readable` and `aukio_writable`.
struct Source { source: u64 = 0 }

struct detail_Source {
    generation:   u32  = 1,
    used:         bool = false,
    kind:         u8   = 0,
    ready:        u8   = 0,
    reader:       u64  = 0,
    reader_index: u8   = 0,
    has_reader:   bool = false,
    writer:       u64  = 0,
    writer_index: u8   = 0,
    has_writer:   bool = false,
    next_free:    i32  = -1,
    // Pipe ends: the other end (or -1 once it closed), and the inbox ring, a chunk of the simulation's byte arena.
    peer:  i32 = -1,
    chunk: i32 = -1,
    head:  i32 = 0,
    len:   i32 = 0,
    // Operating-system kinds: the descriptor (or the signal number) and whether the descriptor is always ready.
    fd:     i64  = -1,
    always: bool = false,
}

var detail_sources:      detail_Source[>..] = [];
var detail_source_free:  i32                = -1;
var detail_source_count: i64                = 0;

fn detail_source_reset() {
    detail_sources.clear();
    detail_source_free = -1;
    detail_source_count = 0;
}

// Allocates a source of `kind` and returns its index.
fn detail_source_alloc(kind: u8, ready: u8) -> i64 {
    var i = detail_source_free;
    if i >= 0 {
        detail_source_free = detail_sources[i as i64].next_free;
    } else {
        detail_sources.push(detail_Source {});
        i = (detail_sources.len - 1) as i32;
    }
    let s .= detail_sources[i as i64];
    s.used = true;
    s.kind = kind;
    s.ready = ready;
    s.has_reader = false;
    s.has_writer = false;
    s.peer = -1;
    s.chunk = -1;
    s.head = 0;
    s.len = 0;
    s.fd = -1;
    s.always = false;
    s.next_free = -1;
    detail_source_count += 1;
    return i;
}

fn detail_source_release(i: i64) {
    let s .= detail_sources[i];
    s.used = false;
    s.generation += 1;
    if s.generation == 0 { s.generation = 1; }
    s.next_free = detail_source_free;
    detail_source_free = i as i32;
    detail_source_count -= 1;
}

fn detail_source_handle(i: i64) -> u64 {
    return ((detail_sources[i].generation as u64) << 32) | (i as u64);
}

// The index a handle names; stops the program when it is stale (a closed stream or a reused slot).
fn detail_source_check(handle: u64) -> i64 {
    detail_require(handle != 0, "aukio: a closed or empty stream was used");
    let i = (handle & 4294967295) as i64;
    detail_require(i < detail_sources.len && detail_sources[i].used && detail_sources[i].generation == ((handle >> 32) as! u32),
                   "aukio: a stale stream or source was used");
    return i;
}

// Forgets a waiting reader or writer; the registration of a task that was woken or killed calls this.
fn detail_source_clear(i: i64, reader: bool) {
    let s .= detail_sources[i];
    if reader { s.has_reader = false; } else { s.has_writer = false; }
    if s.kind != detail_SOURCE_PIPE { detail_os_disarm(i, reader); }
}

// Sets and clears readiness bits and wakes the reader or writer the new bits satisfy.
fn detail_source_update(i: i64, set: u8, clear: u8) {
    let s .= detail_sources[i];
    s.ready = (s.ready | set) & ~clear;
    if s.has_reader && s.ready & (detail_READABLE | detail_READ_CLOSED | detail_FAILED) != 0 {
        let t = s.reader;
        let idx = s.reader_index;
        detail_wake(t, Event.Ready { idx, s.ready }, -1);
    }
    if s.has_writer && s.ready & (detail_WRITABLE | detail_WRITE_CLOSED | detail_FAILED) != 0 {
        let t = s.writer;
        let idx = s.writer_index;
        detail_wake(t, Event.Ready { idx, s.ready }, -1);
    }
}
