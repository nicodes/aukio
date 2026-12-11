namespace aukio;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.os;

// Real sockets: the portable half. A stream or listener is a reactor source of kind SOCKET or LISTENER with cached
// readiness bits. The backend registers it once, edge triggered (epoll `EPOLLET`, kqueue `EV_CLEAR`); an edge sets bits,
// and only a call that finds the operating system out of data or room clears one, so a call that finds its bit set
// goes straight to the system call and one that finds it clear waits first. The loop is single threaded and applies
// edges only between resumes, so an edge can never arrive between a call and the clearing of its bit.
//
// The backend's socket calls return a count or descriptor (zero or more), -1 for "would block", or -(1000 + errno), and
// -999 on a system with no sockets yet.

let detail_WOULD_BLOCK: i64 = -1;
let detail_NO_SOCKETS:  i64 = -999;

// The error a failed backend call reports.
fn detail_sock_err(r: i64) -> Err {
    if r == detail_NO_SOCKETS { return Err.Unsupported; }
    return aukio_sys::err_of((-r - 1000) as i32);
}

// The errno of a failed backend call.
fn detail_sock_errno(r: i64) -> i32 { return (-r - 1000) as i32; }

// Allocates a stream source for descriptor `fd`. `ready` holds the bits it starts with.
fn detail_sock_new(kind: u8, fd: i64, ready: u8, connected: bool) -> i64 {
    let i = detail_source_alloc(kind, ready);
    detail_sources[i].fd = fd;
    detail_sources[i].connected = connected;
    // The readable bit of a new stream is a guess, so the first read goes to the system call; see `detail_sock_readable`.
    if kind == detail_SOURCE_SOCKET && ready & detail_READABLE != 0 { detail_sources[i].ready = ready | detail_GUESS; }
    return i;
}

// Gives the reactor the descriptor of source `i`. Returns the failure, or 0.
fn detail_sock_register(i: i64) -> i64 {
    let r = aukio_sys::sock_register(detail_sources[i].fd, detail_source_handle(i));
    if r == 0 { detail_sources[i].registered = true; }
    return r;
}

// Opens a listening socket. The source starts readable, so the first accept goes to the system call.
fn detail_sock_listen(addr: Addr, backlog: i64, reuse_port: bool) -> Listen {
    let fd = aukio_sys::sock_open(addr.v6);
    if fd < 0 { return Listen { detail_sock_err(fd), TcpListener {} }; }
    let r = aukio_sys::sock_listen(fd, addr.v6, addr.bytes, addr.port, backlog, reuse_port);
    if r < 0 {
        aukio_sys::sock_close(fd);
        return Listen { detail_sock_err(r), TcpListener {} };
    }
    let i = detail_sock_new(detail_SOURCE_LISTENER, fd, detail_READABLE, true);
    let reg = detail_sock_register(i);
    if reg < 0 {
        aukio_sys::sock_close(fd);
        detail_source_release(i);
        return Listen { detail_sock_err(reg), TcpListener {} };
    }
    return Listen { Err.Ok, TcpListener { detail_source_handle(i) } };
}

// Opens an unconnected stream socket. The reactor learns of it when `detail_sock_connect_start` has started the
// connection (an unconnected TCP socket would report a hangup at once).
fn detail_sock_open(v6: bool) -> Opened {
    let fd = aukio_sys::sock_open(v6);
    if fd < 0 { return Opened { detail_sock_err(fd), TcpStream {} }; }
    let i = detail_sock_new(detail_SOURCE_SOCKET, fd, 0, false);
    return Opened { Err.Ok, TcpStream { detail_source_handle(i) } };
}

// Starts connecting. `Err.Ok` when it completed at once, `Err.Again` when the caller must wait until the stream is
// writable and then call `detail_sock_connect_finish`, or the failure.
fn detail_sock_connect_start(handle: u64, addr: Addr) -> Err {
    let i = detail_source_check(handle);
    let s .= detail_sources[i];
    detail_require(s.kind == detail_SOURCE_SOCKET, "aukio::connect: not a stream");
    if s.connected || s.registered { return Err.Invalid; }
    let r = aukio_sys::sock_connect(s.fd, addr.v6, addr.bytes, addr.port);
    if r != 0 && r != detail_WOULD_BLOCK { return detail_sock_err(r); }
    let reg = detail_sock_register(i);
    if reg < 0 { return detail_sock_err(reg); }
    if r == 0 {
        s.connected = true;
        s.ready = s.ready | detail_WRITABLE;
        return Err.Ok;
    }
    return Err.Again;
}

// Called when a connecting stream was reported writable or failed: the connection's outcome, or `Err.Again` when the
// report was spurious.
fn detail_sock_connect_finish(handle: u64) -> Err {
    let i = detail_source_check(handle);
    let s .= detail_sources[i];
    if s.ready & (detail_WRITABLE | detail_WRITE_CLOSED | detail_FAILED) == 0 { return Err.Again; }
    let e = aukio_sys::sock_so_error(s.fd);
    if e != 0 {
        s.err = e;
        s.ready = s.ready | detail_FAILED;
        return aukio_sys::err_of(e);
    }
    s.ready = s.ready & ~detail_FAILED;
    s.connected = true;
    return Err.Ok;
}

// One accept attempt: `Ok` with the stream, `Again` when no connection waits, `TooManyFiles` (and the listener stays
// readable) when the process or system is out of descriptors or memory, or another failure. A connection that was
// aborted before accept is skipped, and the loop tries the next.
fn detail_sock_try_accept(handle: u64) -> Accepted {
    let i = detail_source_check(handle);
    let l .= detail_sources[i];
    detail_require(l.kind == detail_SOURCE_LISTENER, "aukio::accept: not a listener");
    if l.ready & detail_READABLE == 0 { return Accepted { Err.Again, TcpStream {} }; }
    var ip:   u8[16] = [0; 16];
    var port: i64    = 0;
    var v6 = false;
    for attempt in 16 {
        let r = aukio_sys::sock_accept(l.fd, ip, port, v6);
        if r >= 0 {
            let n = detail_sock_new(detail_SOURCE_SOCKET, r, detail_READABLE | detail_WRITABLE, true);
            let reg = detail_sock_register(n);
            if reg < 0 {
                aukio_sys::sock_close(r);
                detail_source_release(n);
                return Accepted { detail_sock_err(reg), TcpStream {} };
            }
            return Accepted { Err.Ok, TcpStream { detail_source_handle(n) } };
        }
        if r == detail_WOULD_BLOCK {
            l.ready = l.ready & ~detail_READABLE;
            return Accepted { Err.Again, TcpStream {} };
        }
        if r == detail_NO_SOCKETS { return Accepted { Err.Unsupported, TcpStream {} }; }
        if !aukio_sys::accept_retry(detail_sock_errno(r)) { return Accepted { aukio_sys::err_of(detail_sock_errno(r)), TcpStream {} }; }
    }
    return Accepted { Err.Again, TcpStream {} };
}

// One read attempt on a stream. `Ok` with the bytes read (0 at end of file), `Again` when nothing can be read yet, or a
// failure. A read that fills less than the buffer proves the system's buffer empty, so it clears readability without
// another call (the bit comes back with the next edge).
fn detail_sock_try_read(handle: u64, out: u8[:]) -> Io {
    let i = detail_source_check(handle);
    let s .= detail_sources[i];
    if !s.connected { return Io { 0, Err.Invalid }; }
    if s.err != 0 { return Io { 0, aukio_sys::err_of(s.err) }; }
    if out.len == 0 { return Io { 0, Err.Ok }; }
    if s.ready & (detail_READABLE | detail_READ_CLOSED | detail_FAILED) == 0 { return Io { 0, Err.Again }; }
    s.ready = s.ready & ~detail_GUESS;
    let n = aukio_sys::sock_recv(s.fd, out[0], out.len);
    if n > 0 {
        if n < out.len { s.ready = s.ready & ~detail_READABLE; }
        return Io { n, Err.Ok };
    }
    if n == 0 {
        s.ready = s.ready | detail_READ_CLOSED;
        return Io { 0, Err.Ok };
    }
    if n == detail_WOULD_BLOCK {
        s.ready = s.ready & ~(detail_READABLE | detail_FAILED);
        return Io { 0, Err.Again };
    }
    if n == detail_NO_SOCKETS { return Io { 0, Err.Unsupported }; }
    s.err = detail_sock_errno(n);
    s.ready = s.ready | detail_FAILED;
    return Io { 0, aukio_sys::err_of(s.err) };
}

// Whether a read on the stream would find something now: bytes, the end of the stream or a failure. The readiness bit says so
// when an edge set it; a stream that has not been read yet starts with the bit set as a guess (`detail_GUESS`), so it is confirmed with a peek
// (one system call, once; the read that follows would have made it anyway).
fn detail_sock_readable(handle: u64) -> bool {
    let i = detail_source_check(handle);
    let s .= detail_sources[i];
    if !s.connected || s.err != 0 { return true; }
    if s.ready & (detail_READABLE | detail_READ_CLOSED | detail_FAILED) == 0 { return false; }
    if s.ready & detail_GUESS == 0 || s.ready & (detail_READ_CLOSED | detail_FAILED) != 0 { return true; }
    s.ready = s.ready & ~detail_GUESS;
    var b: u8 = 0;
    let n = aukio_sys::sock_peek(s.fd, b, 1);
    if n > 0 { return true; }
    if n == 0 {
        s.ready = s.ready | detail_READ_CLOSED;
        return true;
    }
    if n == detail_WOULD_BLOCK {
        s.ready = s.ready & ~(detail_READABLE | detail_FAILED);
        return false;
    }
    if n == detail_NO_SOCKETS { return true; }
    s.err = detail_sock_errno(n);
    s.ready = s.ready | detail_FAILED;
    return true;
}

// One write attempt on a stream. `Ok` with the bytes accepted, `Again` when the system's buffer is full, `Closed` after
// `shutdown_write` or when the peer is gone, or a failure.
fn detail_sock_try_write(handle: u64, data: const u8[:]) -> Io {
    let i = detail_source_check(handle);
    let s .= detail_sources[i];
    if !s.connected { return Io { 0, Err.Invalid }; }
    if s.err != 0 { return Io { 0, aukio_sys::err_of(s.err) }; }
    if s.ready & detail_WRITE_CLOSED != 0 { return Io { 0, Err.Closed }; }
    if data.len == 0 { return Io { 0, Err.Ok }; }
    if s.ready & (detail_WRITABLE | detail_FAILED) == 0 { return Io { 0, Err.Again }; }
    let n = aukio_sys::sock_send(s.fd, data[0], data.len);
    if n >= 0 { return Io { n, Err.Ok }; }
    if n == detail_WOULD_BLOCK {
        s.ready = s.ready & ~(detail_WRITABLE | detail_FAILED);
        return Io { 0, Err.Again };
    }
    if n == detail_NO_SOCKETS { return Io { 0, Err.Unsupported }; }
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

// Closes a stream or listener: tasks that wait on it are woken, the reactor forgets the descriptor before it is closed,
// and the slot is freed, so any later use of the handle or a copy of it stops the program.
fn detail_sock_close(handle: u64) {
    let i = detail_source_check(handle);
    detail_source_update(i, detail_FAILED, 0);
    let s .= detail_sources[i];
    if s.registered { aukio_sys::sock_unregister(s.fd); }
    aukio_sys::sock_close(s.fd);
    detail_source_release(i);
}

fn detail_sock_shutdown_write(handle: u64) {
    let i = detail_source_check(handle);
    let s .= detail_sources[i];
    if s.connected && s.ready & detail_WRITE_CLOSED == 0 { aukio_sys::sock_shutdown_write(s.fd); }
    s.ready = s.ready | detail_WRITE_CLOSED;
}
