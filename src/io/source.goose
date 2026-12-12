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
// A real stream socket and a real listening socket: edge triggered, with cached readiness bits (3.7).
let detail_SOURCE_SOCKET:   u8 = 6;
let detail_SOURCE_LISTENER: u8 = 7;
// The simulation backend's listener: connections wait in a queue until a task accepts them.
let detail_SOURCE_SIMLISTEN: u8 = 8;
// The parent's end of a pipe to or from a child process: edge triggered, with cached readiness bits, like a socket.
let detail_SOURCE_OSPIPE: u8 = 9;
// A child process's exit: level triggered and armed only while a task waits, like a watched descriptor.
let detail_SOURCE_PROC: u8 = 10;
// The simulation backend's scripted child's exit: readable from the moment the script ends.
let detail_SOURCE_SIMPROC: u8 = 11;

// True for the kinds that keep their readiness bits in the source (the simulation's pipes and listeners, the real
// sockets), as opposed to the level-triggered kinds that are armed only while a task waits.
fn detail_is_cached(kind: u8) -> bool {
    return kind == detail_SOURCE_PIPE || kind == detail_SOURCE_SOCKET || kind == detail_SOURCE_LISTENER || kind == detail_SOURCE_SIMLISTEN ||
           kind == detail_SOURCE_OSPIPE || kind == detail_SOURCE_SIMPROC;
}

// True for the kinds the operating system reports on (a task that waits on one keeps the real loop alive).
fn detail_is_real(kind: u8) -> bool {
    return kind != detail_SOURCE_PIPE && kind != detail_SOURCE_SIMLISTEN && kind != detail_SOURCE_SIMPROC;
}

// A descriptor or event the application watches for readiness; made by `aukio::watch_fd` or `aukio::watch_console`
// and passed to `aukio::readable` and `aukio::writable`.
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
    // Pipe ends: the index of the end's record in `detail_pipes`, or -1.
    aux: i32 = -1,
    // Operating-system kinds: the descriptor (or the signal number) and whether the descriptor is always ready.
    fd:     i64  = -1,
    always: bool = false,
    // Sockets: the first error the operating system reported (an errno, 0 for none), whether the stream is connected,
    // and whether the reactor knows the descriptor. Simulated streams made by `tcp_socket` and `aukio::accept` are `net`:
    // `shutdown` closes them with the real sockets.
    err:        i32  = 0,
    connected:  bool = false,
    registered: bool = false,
    net:        bool = false,
}

// A simulated pipe end's own state, kept outside the source so a real connection does not pay for it: the other end
// (or -1 once it closed), and the inbox ring, a chunk of the simulation's byte arena with its read position and fill.
// `sink` is the index of the scripted child whose input this end is, or -1: bytes written to it are recorded at once.
struct detail_Pipe { peer: i32 = -1, chunk: i32 = -1, head: i32 = 0, len: i32 = 0, next_free: i32 = -1, sink: i32 = -1 }
var detail_pipes:     detail_Pipe[>..] = [];
var detail_pipe_free: i32              = -1;

var detail_sources:      detail_Source[>..] = [];
var detail_source_free:  i32                = -1;
var detail_source_count: i64                = 0;

fn detail_source_reset() {
    detail_pipes.clear();
    detail_pipe_free = -1;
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
    s.aux = -1;
    s.fd = -1;
    s.always = false;
    s.err = 0;
    s.connected = false;
    s.registered = false;
    s.net = false;
    s.next_free = -1;
    if kind == detail_SOURCE_PIPE {
        var k = detail_pipe_free;
        if k >= 0 {
            detail_pipe_free = detail_pipes[k as i64].next_free;
        } else {
            detail_pipes.push(detail_Pipe {});
            k = (detail_pipes.len - 1) as i32;
        }
        detail_pipes[k as i64] = detail_Pipe {};
        detail_sources[i].aux = k;
    }
    detail_source_count += 1;
    return i;
}

fn detail_source_release(i: i64) {
    let s .= detail_sources[i];
    if s.aux >= 0 {
        detail_pipes[s.aux as i64].next_free = detail_pipe_free;
        detail_pipe_free = s.aux;
        s.aux = -1;
    }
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

// True when `handle` names a source that is still open: for cleanup that must not stop the program on a handle the
// application closed itself.
fn detail_source_live(handle: u64) -> bool {
    if handle == 0 { return false; }
    let i = (handle & 4294967295) as i64;
    return i < detail_sources.len && detail_sources[i].used && detail_sources[i].generation == ((handle >> 32) as! u32);
}

// Forgets a waiting reader or writer; the registration of a task that was woken or killed calls this.
fn detail_source_clear(i: i64, reader: bool) {
    let s .= detail_sources[i];
    if reader { s.has_reader = false; } else { s.has_writer = false; }
    if detail_is_real(s.kind) { detail_os_disarm(i, reader); }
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
