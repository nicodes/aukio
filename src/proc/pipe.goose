namespace aukio;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.arena;
import src.io.os;
import src.io.sock;
import src.sim.pipe;
import src.proc.command;

// Child processes, part two: the parent's ends of the pipes. On the operating-system backend a pipe end is a source of
// kind OSPIPE with cached readiness bits, edge triggered like a socket: Linux and macOS register the nonblocking
// descriptor with epoll or kqueue; Windows starts overlapped reads and writes on a named pipe and reports their
// completion (sys/windows.goose). Under the simulation backend the ends are in-memory pipes (src/sim/pipe.goose). Both
// kinds share the read-ahead buffers that `aukio::read_until` and `aukio::read_line` keep for bytes past a delimiter.

// A pipe end's read-ahead: an arena chunk at `off` holding `cap` bytes, of which `len` from `head` are unread.
// `scanned` bytes from `head` are known not to hold `delim`, so a long message is searched once, not on every
// arrival. `oversized` is set while the parts of a message longer than the caller's buffer are being handed out.
struct detail_ReadAhead {
    off:       i64  = -1,
    cap:       i64  = 0,
    head:      i64  = 0,
    len:       i64  = 0,
    scanned:   i64  = 0,
    delim:     i32  = -1,
    oversized: bool = false,
}
// Indexed by source index; grown on first use.
var detail_ras: detail_ReadAhead[>..] = [];
// Pipe ends that are open, for `aukio_testing::held` and for closing them at shutdown.
var detail_pipe_ends: i64 = 0;

fn detail_ra_reset() {
    detail_ras.clear();
    detail_pipe_ends = 0;
}

fn detail_ra_of(i: i64) -> i64 {
    while detail_ras.len <= i { detail_ras.push(detail_ReadAhead {}); }
    return i;
}

fn detail_ra_free(i: i64) {
    if i >= detail_ras.len { return; }
    let ra .= detail_ras[i];
    detail_arena_release(ra.off, ra.cap);
    ra.off = -1;
    ra.cap = 0;
    ra.head = 0;
    ra.len = 0;
    ra.scanned = 0;
    ra.oversized = false;
}

// Opens an operating-system pipe for a child: the parent's end becomes a source (nonblocking, registered with the
// reactor) and the child's end, a descriptor or handle that only the child will use, is returned in `child_end`.
fn detail_ospipe_open(parent_reads: bool, parent: u64&, child_end: i64&) -> Err {
    var p: i64 = -1;
    var c: i64 = -1;
    let r = aukio_sys::pipe_open(parent_reads, p, c);
    if r < 0 { return detail_sock_err(r); }
    let i = detail_source_alloc(detail_SOURCE_OSPIPE, if parent_reads { detail_READABLE } else { detail_WRITABLE });
    detail_sources[i].fd = p;
    detail_sources[i].connected = true;
    let reg = aukio_sys::pipe_register(p, detail_source_handle(i), parent_reads);
    if reg < 0 {
        aukio_sys::pipe_close(p);
        aukio_sys::child_end_close(c);
        detail_source_release(i);
        return detail_sock_err(reg);
    }
    detail_sources[i].registered = true;
    detail_pipe_ends += 1;
    parent = detail_source_handle(i);
    child_end = c;
    return Err.Ok;
}

// The source index of a pipe, checked: a stale or closed pipe stops the program.
fn detail_pipe_index(p: Pipe) -> i64 {
    let i = detail_source_check(p.source);
    let kind = detail_sources[i].kind;
    detail_require(kind == detail_SOURCE_OSPIPE || kind == detail_SOURCE_PIPE, "aukio: not a pipe");
    return i;
}

// One read attempt on an operating-system pipe end, straight from the system.
fn detail_ospipe_try_read(handle: u64, out: u8[:]) -> Io {
    let i = detail_source_check(handle);
    let s .= detail_sources[i];
    if s.err != 0 { return Io { 0, aukio_sys::err_of(s.err) }; }
    if out.len == 0 { return Io { 0, Err.Ok }; }
    if s.ready & (detail_READABLE | detail_READ_CLOSED | detail_FAILED) == 0 { return Io { 0, Err.Again }; }
    let n = aukio_sys::pipe_read(s.fd, out[0], out.len);
    if n > 0 { return Io { n, Err.Ok }; }
    if n == 0 {
        s.ready = s.ready | detail_READ_CLOSED;
        return Io { 0, Err.Ok };
    }
    if n == detail_WOULD_BLOCK {
        s.ready = s.ready & ~(detail_READABLE | detail_FAILED | detail_READ_CLOSED);
        return Io { 0, Err.Again };
    }
    s.err = detail_sock_errno(n);
    s.ready = s.ready | detail_FAILED;
    return Io { 0, aukio_sys::err_of(s.err) };
}

// One write attempt on an operating-system pipe end. `Closed` once the child closed its end.
fn detail_ospipe_try_write(handle: u64, data: const u8[:]) -> Io {
    let i = detail_source_check(handle);
    let s .= detail_sources[i];
    if s.err != 0 { return Io { 0, aukio_sys::err_of(s.err) }; }
    if s.ready & detail_WRITE_CLOSED != 0 { return Io { 0, Err.Closed }; }
    if data.len == 0 { return Io { 0, Err.Ok }; }
    if s.ready & (detail_WRITABLE | detail_FAILED) == 0 { return Io { 0, Err.Again }; }
    let n = aukio_sys::pipe_write(s.fd, data[0], data.len);
    if n >= 0 { return Io { n, Err.Ok }; }
    if n == detail_WOULD_BLOCK {
        s.ready = s.ready & ~(detail_WRITABLE | detail_FAILED);
        return Io { 0, Err.Again };
    }
    let e = detail_sock_errno(n);
    let err = aukio_sys::err_of(e);
    match err {
        Closed => { s.ready = s.ready | detail_WRITE_CLOSED; },
        _ => {
            s.err = e;
            s.ready = s.ready | detail_FAILED;
        },
    }
    return Io { 0, err };
}

// One read attempt on a pipe end of either backend, skipping the read-ahead.
fn detail_pipe_raw_read(handle: u64, out: u8[:]) -> Io {
    let i = detail_source_check(handle);
    if detail_sources[i].kind == detail_SOURCE_PIPE { return detail_pipe_try_read(handle, out); }
    return detail_ospipe_try_read(handle, out);
}

// One write attempt on a pipe end of either backend.
fn detail_pipe_try_write_any(handle: u64, data: const u8[:]) -> Io {
    let i = detail_source_check(handle);
    if detail_sources[i].kind == detail_SOURCE_PIPE { return detail_pipe_try_write(handle, data); }
    return detail_ospipe_try_write(handle, data);
}

// Moves `n` bytes from the front of the read-ahead of source `i` to `out`.
fn detail_ra_take(i: i64, out: u8[:], n: i64) {
    let ra .= detail_ras[i];
    if n > 0 { copy_bytes(out, detail_arena[ra.off + ra.head..ra.off + ra.head + n]); }
    ra.head += n;
    ra.len -= n;
    ra.scanned = max(0, ra.scanned - n);
    if ra.len == 0 { ra.head = 0; }
}

// One read attempt for `aukio::read_pipe`: bytes left in the read-ahead first, then the system.
fn detail_pipe_try_read_any(handle: u64, out: u8[:]) -> Io {
    let i = detail_source_check(handle);
    if i < detail_ras.len && detail_ras[i].len > 0 && out.len > 0 {
        let n = min(out.len, detail_ras[i].len);
        detail_ra_take(i, out, n);
        return Io { n, Err.Ok };
    }
    return detail_pipe_raw_read(handle, out);
}

// One attempt at a delimited message for `aukio::read_until`: `Err.Again` when more bytes must arrive first. The bytes
// of an unfinished message stay in the read-ahead, so a call that is cancelled or timed out loses nothing. A message
// longer than `out` comes back in parts, each with `Err.Invalid`: `delimited` false while more of it follows, true on
// its last part. Only a result with `Err.Ok` and `delimited` true is a whole message.
fn detail_pipe_try_until(handle: u64, delim: u8, out: u8[:]) -> Line {
    let i = detail_ra_of(detail_source_check(handle));
    if detail_ras[i].delim != delim {
        detail_ras[i].delim = delim;
        detail_ras[i].scanned = 0;
    }
    loop {
        {
            let ra .= detail_ras[i];
            if ra.len > 0 {
                let at = ra.off + ra.head;
                // Only the bytes that arrived since the last look are searched.
                var k = find_byte(detail_arena[at + ra.scanned..at + ra.len], 0, delim);
                if k >= 0 { k += ra.scanned; } else { ra.scanned = ra.len; }
                if k >= 0 && k <= out.len {
                    let part = ra.oversized;
                    detail_ra_take(i, out, k);
                    detail_ras[i].head += 1;
                    detail_ras[i].len -= 1;
                    detail_ras[i].scanned = 0;
                    detail_ras[i].oversized = false;
                    if detail_ras[i].len == 0 { detail_ras[i].head = 0; }
                    return Line { if part { Err.Invalid } else { Err.Ok }, k, true };
                }
                if k > out.len || ra.len > out.len {
                    // Longer than `out`: hand over its next part; the rest stays for the next call.
                    ra.oversized = true;
                    detail_ra_take(i, out, out.len);
                    return Line { Err.Invalid, out.len, false };
                }
            }
        }
        // Room for more: the read-ahead must be able to hold the longest message plus its delimiter.
        {
            let ra .= detail_ras[i];
            if ra.off < 0 {
                ra.cap = detail_arena_cap(min(max(out.len + 1, 4096), 65536));
                ra.off = detail_arena_alloc(ra.cap);
                ra.head = 0;
                ra.len = 0;
            }
            if ra.head + ra.len == ra.cap && ra.head > 0 {
                copy_bytes(detail_arena[ra.off..ra.off + ra.len], detail_arena[ra.off + ra.head..ra.off + ra.head + ra.len]);
                ra.head = 0;
            }
            if ra.len == ra.cap {
                let cap = detail_arena_cap(min(ra.cap * 2, out.len + 1));
                let off = detail_arena_alloc(cap);
                copy_bytes(detail_arena[off..off + ra.len], detail_arena[ra.off..ra.off + ra.len]);
                detail_arena_release(ra.off, ra.cap);
                ra.off = off;
                ra.cap = cap;
            }
        }
        let ra = detail_ras[i];
        let from = ra.off + ra.head + ra.len;
        let r = detail_pipe_raw_read(handle, detail_arena[from..ra.off + ra.cap]);
        if r.err != Err.Ok { return Line { r.err, 0, false }; }
        if r.n == 0 {
            // The end of the stream: the last bytes, without a delimiter, then 0. The last part of an oversized
            // message is still reported as one.
            let n = detail_ras[i].len;
            let part = detail_ras[i].oversized && n > 0;
            detail_ra_take(i, out, n);
            detail_ras[i].oversized = false;
            return Line { if part { Err.Invalid } else { Err.Ok }, n, false };
        }
        detail_ras[i].len += r.n;
    }
}

// Closes a pipe end of either backend: its waiting tasks are woken, the read-ahead is dropped and the slot freed.
fn detail_pipe_close_any(handle: u64) {
    let i = detail_source_check(handle);
    detail_ra_free(i);
    if detail_sources[i].kind == detail_SOURCE_PIPE {
        detail_pipe_close(handle);
        return;
    }
    detail_source_update(i, detail_FAILED, 0);
    let s .= detail_sources[i];
    if s.registered { aukio_sys::pipe_unregister(s.fd); }
    aukio_sys::pipe_close(s.fd);
    detail_source_release(i);
    detail_pipe_ends -= 1;
}

// Closes the parent's end of a pipe. Closing a child's stdin (or a pipe to the child) is how the child learns that no
// more input comes: it reads the end of the stream. Closing a pipe from the child makes its next write fail. A task
// waiting on the pipe at that moment wakes with `Err.Closed`; starting a call with the closed handle or a copy of it
// later stops the program. Never waits. On Windows
// bytes already accepted by `aukio::write_pipe` are still delivered before the pipe closes.
fn close_pipe(p: Pipe&) {
    detail_pipe_index(p);
    detail_pipe_close_any(p.source);
    p.source = 0;
}
