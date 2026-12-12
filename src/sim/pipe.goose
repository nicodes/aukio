namespace aukio;
import src.types.types;
import src.core.state;
import src.io.source;

// The simulation backend's in-memory streams. A pipe is two sources, each with an inbox ring in a shared byte arena.
// Readability, writability, end of file and failure follow the readiness protocol the socket backends will use, and
// seeded fault injection (`aukio_testing::faults`) makes reads and writes short, spurious or reset.

struct detail_Chunk { off: i64 = 0, cap: i64 = 0, used: bool = false }
var detail_sim_bytes: u8[>..]           = [];
var detail_chunks:    detail_Chunk[>..] = [];

// Fault rates in thousandths per operation.
var detail_fault_again: i64 = 0;
var detail_fault_short: i64 = 0;
var detail_fault_reset: i64 = 0;
var detail_rng:         u64 = 1;

fn detail_sim_reset() {
    detail_sim_bytes.clear();
    detail_chunks.clear();
    detail_fault_again = 0;
    detail_fault_short = 0;
    detail_fault_reset = 0;
    detail_rng_seed(0);
}

fn detail_rng_seed(seed: i64) {
    // splitmix64, so that every seed, 0 included, starts a good stream.
    var z = (seed as! u64) + 11400714819323198485;
    z = (z ^ (z >> 30)) * 13787848793156543929;
    z = (z ^ (z >> 27)) * 10723151780598845931;
    detail_rng = z ^ (z >> 31);
    if detail_rng == 0 { detail_rng = 1; }
}

// The next number of a xorshift64* stream; the same seed gives the same stream on every run.
fn detail_rand() -> u64 {
    var x = detail_rng;
    x = x ^ (x >> 12);
    x = x ^ (x << 25);
    x = x ^ (x >> 27);
    detail_rng = x;
    return x * 2685821657736338717;
}

// A number in 0..n.
fn detail_rand_below(n: i64) -> i64 { return ((detail_rand() >> 11) % (n as u64)) as i64; }

// True with probability `permille` in a thousand.
fn detail_chance(permille: i64) -> bool {
    if permille <= 0 { return false; }
    return detail_rand_below(1000) < permille;
}

fn detail_chunk_alloc(cap: i64) -> i32 {
    for i in detail_chunks.len {
        if !detail_chunks[i].used && detail_chunks[i].cap == cap {
            detail_chunks[i].used = true;
            return i as i32;
        }
    }
    let off = detail_sim_bytes.len;
    // push, not resize: a frame in the application's task table may hold a slice of this array, and Goose only allows growth
    // by push while one might (§5.1)
    for i in cap { detail_sim_bytes.push(0); }
    detail_chunks.push(detail_Chunk { off, cap, true });
    return (detail_chunks.len - 1) as i32;
}

// The index of the pipe record of source `i`.
fn detail_pi(i: i64) -> i64 { return detail_sources[i].aux; }

// Creates two connected streams whose inboxes hold `capacity` bytes each, and returns their source handles.
fn detail_pipe_open(capacity: i64, a: u64&, b: u64&) {
    detail_require(capacity > 0, "aukio_testing::pipe: the capacity must be positive");
    let ia = detail_source_alloc(detail_SOURCE_PIPE, detail_WRITABLE);
    let ib = detail_source_alloc(detail_SOURCE_PIPE, detail_WRITABLE);
    detail_sources[ia].connected = true;
    detail_sources[ib].connected = true;
    detail_pipes[detail_pi(ia)].peer = ib as i32;
    detail_pipes[detail_pi(ib)].peer = ia as i32;
    detail_pipes[detail_pi(ia)].chunk = detail_chunk_alloc(capacity);
    detail_pipes[detail_pi(ib)].chunk = detail_chunk_alloc(capacity);
    a = detail_source_handle(ia);
    b = detail_source_handle(ib);
}

fn detail_pipe_cap(i: i64) -> i64 { return detail_chunks[detail_pipes[detail_pi(i)].chunk as i64].cap; }

// One read attempt: `Ok` with the bytes moved (0 at end of file), `Again` when nothing can be read yet, or a failure.
fn detail_pipe_try_read(handle: u64, out: u8[:]) -> Io {
    let i = detail_source_check(handle);
    let s .= detail_sources[i];
    let q .= detail_pipes[s.aux as i64];
    if !s.connected { return Io { 0, Err.Invalid }; }
    if s.ready & detail_FAILED != 0 { return Io { 0, Err.Reset }; }
    if out.len == 0 { return Io { 0, Err.Ok }; }
    if q.len == 0 {
        if s.ready & detail_READ_CLOSED != 0 { return Io { 0, Err.Ok }; }
        detail_source_update(i, 0, detail_READABLE);
        return Io { 0, Err.Again };
    }
    if detail_chance(detail_fault_reset) {
        detail_source_update(i, detail_FAILED, 0);
        return Io { 0, Err.Reset };
    }
    if detail_chance(detail_fault_again) { return Io { 0, Err.Again }; }
    var n = out.len;
    if q.len < n { n = q.len; }
    if n > 1 && detail_chance(detail_fault_short) { n = 1 + detail_rand_below(n - 1); }
    let chunk .= detail_chunks[q.chunk as i64];
    for k in n { out[k] = detail_sim_bytes[chunk.off + ((q.head + k) % chunk.cap)]; }
    q.head = ((q.head + n) % chunk.cap) as i32;
    q.len -= n as i32;
    if q.len == 0 && s.ready & detail_READ_CLOSED == 0 { detail_source_update(i, 0, detail_READABLE); }
    if q.peer >= 0 { detail_source_update(q.peer, detail_WRITABLE, 0); }
    return Io { n, Err.Ok };
}

// One write attempt: `Ok` with the bytes moved, `Again` when the peer's inbox is full, `Closed` when the peer closed.
fn detail_pipe_try_write(handle: u64, data: const u8[:]) -> Io {
    let i = detail_source_check(handle);
    let s .= detail_sources[i];
    let q .= detail_pipes[s.aux as i64];
    if !s.connected { return Io { 0, Err.Invalid }; }
    if s.ready & detail_FAILED != 0 { return Io { 0, Err.Reset }; }
    if s.ready & detail_WRITE_CLOSED != 0 || q.peer < 0 { return Io { 0, Err.Closed }; }
    if data.len == 0 { return Io { 0, Err.Ok }; }
    let p .= detail_pipes[detail_sources[q.peer].aux as i64];
    let chunk .= detail_chunks[p.chunk as i64];
    let space = chunk.cap - p.len;
    if space == 0 {
        detail_source_update(i, 0, detail_WRITABLE);
        return Io { 0, Err.Again };
    }
    if detail_chance(detail_fault_reset) {
        detail_source_update(i, detail_FAILED, 0);
        detail_source_update(q.peer, detail_FAILED, 0);
        return Io { 0, Err.Reset };
    }
    if detail_chance(detail_fault_again) { return Io { 0, Err.Again }; }
    var n = data.len;
    if space < n { n = space; }
    if n > 1 && detail_chance(detail_fault_short) { n = 1 + detail_rand_below(n - 1); }
    for k in n { detail_sim_bytes[chunk.off + ((p.head + p.len + k) % chunk.cap)] = data[k]; }
    p.len += n as i32;
    if space - n == 0 { detail_source_update(i, 0, detail_WRITABLE); }
    detail_source_update(q.peer, detail_READABLE, 0);
    if p.sink >= 0 { detail_sim_child_drain(p.sink, detail_source_handle(q.peer)); }
    return Io { n, Err.Ok };
}

// Closes one end: the peer reads what was sent, then sees end of file, and can no longer write.
fn detail_pipe_close(handle: u64) {
    let i = detail_source_check(handle);
    let peer = detail_pipes[detail_pi(i)].peer;
    if peer >= 0 {
        detail_pipes[detail_pi(peer)].peer = -1;
        detail_source_update(peer, detail_READ_CLOSED | detail_READABLE, 0);
        detail_source_update(peer, detail_WRITE_CLOSED, 0);
        if detail_pipes[detail_pi(peer)].sink >= 0 { detail_sim_child_eof(detail_pipes[detail_pi(peer)].sink, detail_source_handle(peer)); }
    }
    // Wake anything of ours that still waits, then free the slot and the inbox.
    detail_source_update(i, detail_FAILED, 0);
    let chunk = detail_pipes[detail_pi(i)].chunk;
    if chunk >= 0 { detail_chunks[chunk as i64].used = false; }
    detail_source_release(i);
}

fn detail_pipe_shutdown_write(handle: u64) {
    let i = detail_source_check(handle);
    detail_sources[i].ready = detail_sources[i].ready | detail_WRITE_CLOSED;
    let peer = detail_pipes[detail_pi(i)].peer;
    if peer >= 0 {
        detail_source_update(peer, detail_READ_CLOSED | detail_READABLE, 0);
        if detail_pipes[detail_pi(peer)].sink >= 0 { detail_sim_child_eof(detail_pipes[detail_pi(peer)].sink, detail_source_handle(peer)); }
    }
    detail_source_update(i, detail_WRITE_CLOSED, 0);
}
