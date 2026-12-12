namespace aukio;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.os;
import src.io.sock;
import src.sim.pipe;
import src.sim.net;

// TCP: addresses, listeners and streams. With the operating-system backend (the default) they are real sockets on Linux
// and macOS (Windows is not implemented yet: the calls report `Err.Unsupported`); with the simulation backend
// (`aukio_testing::use_sim`) they are in-memory streams with the same API and failure paths. Reads and writes go to the
// application's own buffers, and waiting is done by the `aukio_*` coroutines in coro/net.goose.

// An IPv4 or IPv6 address and a port. For IPv4 only the first four bytes of `bytes` are used.
struct Addr { v6: bool = false, bytes: u8[16] = [0; 16], port: u16 = 0 }
// A connected stream: the reactor source behind it, with its generation. The source is 0 once the stream is closed.
struct TcpStream { source: u64 = 0 }
// A socket listening for connections.
struct TcpListener { source: u64 = 0 }
// What `tcp_listen` returns: the error and, when it is `Err.Ok`, the listener.
struct Listen { err: Err, listener: TcpListener }
// What `aukio::accept` returns: the error and, when it is `Err.Ok`, the new stream.
struct Accepted { err: Err, stream: TcpStream }
// What `tcp_socket` returns: the error and, when it is `Err.Ok`, an unconnected stream for `aukio::connect`.
struct Opened { err: Err, stream: TcpStream }
// What the address functions return: the error and, when it is `Err.Ok`, the address.
struct AddrResult { err: Err, addr: Addr }

// The IPv4 address `a.b.c.d` on `port`.
fn addr_v4(a: u8, b: u8, c: u8, d: u8, port: u16) -> Addr {
    var r = Addr { false, [0; 16], port };
    r.bytes[0] = a;
    r.bytes[1] = b;
    r.bytes[2] = c;
    r.bytes[3] = d;
    return r;
}

// The wildcard IPv4 address on `port`.
fn any_v4(port: u16) -> Addr { return addr_v4(0, 0, 0, 0, port); }

// The IPv4 loopback address on `port`.
fn localhost_v4(port: u16) -> Addr { return addr_v4(127, 0, 0, 1, port); }

// The wildcard IPv6 address on `port`. A listener on it accepts IPv6 connections only; listen on `any_v4` as well for
// IPv4 (the setting is explicit because its default differs between operating systems).
fn any_v6(port: u16) -> Addr { return Addr { true, [0; 16], port }; }

// The IPv6 loopback address on `port`.
fn localhost_v6(port: u16) -> Addr {
    var r = Addr { true, [0; 16], port };
    r.bytes[15] = 1;
    return r;
}

// Reads a decimal number of at most `limit` from `s[from..]`; returns the position after it, or -1.
fn detail_parse_number(s: const u8[:], from: i64, limit: i64, out: i64&) -> i64 {
    var i = from;
    var v = 0;
    while i < s.len && s[i] >= '0' && s[i] <= '9' {
        v = v * 10 + (s[i] - '0');
        if v > limit { return -1; }
        i += 1;
    }
    if i == from { return -1; }
    out = v;
    return i;
}

fn detail_hex_digit(c: u8) -> i64 {
    if c >= '0' && c <= '9' { return c - '0'; }
    if c >= 'a' && c <= 'f' { return (c - 'a') as i64 + 10; }
    if c >= 'A' && c <= 'F' { return (c - 'A') as i64 + 10; }
    return -1;
}

// Reads the groups of an IPv6 address from `s[from..to]` into `groups`, `count` of them; a `::` is recorded as the index
// `gap` of the group before which zeros belong (-1 when there is none).
fn detail_parse_groups(s: const u8[:], from: i64, to: i64, groups: i64[8]&, count: i64&, gap: i64&) -> bool {
    var i = from;
    count = 0;
    gap = -1;
    if i + 1 < to && s[i] == ':' && s[i + 1] == ':' {
        gap = 0;
        i += 2;
    } else if i < to && s[i] == ':' {
        return false;
    }
    while i < to {
        var v = 0;
        var digits = 0;
        while i < to && detail_hex_digit(s[i]) >= 0 {
            v = v * 16 + detail_hex_digit(s[i]);
            digits += 1;
            i += 1;
            if digits > 4 { return false; }
        }
        if digits == 0 { return false; }
        if count >= 8 { return false; }
        groups[count] = v;
        count += 1;
        if i == to { break; }
        if s[i] != ':' { return false; }
        i += 1;
        if i < to && s[i] == ':' {
            if gap >= 0 { return false; }
            gap = count;
            i += 1;
        } else if i == to {
            return false;
        }
    }
    return true;
}

// Parses `a.b.c.d:port` or `[ipv6]:port`. `Err.Invalid` for anything else.
fn parse_addr(text: const u8[:]) -> AddrResult {
    let bad = AddrResult { Err.Invalid, Addr {} };
    var r = Addr {};
    var port = 0;
    if text.len > 0 && text[0] == '[' {
        var close = 1;
        while close < text.len && text[close] != ']' { close += 1; }
        if close >= text.len || close + 1 >= text.len || text[close + 1] != ':' { return bad; }
        let end = detail_parse_number(text, close + 2, 65535, port);
        if end != text.len { return bad; }
        var groups: i64[8] = [0; 8];
        var count = 0;
        var gap = -1;
        if !detail_parse_groups(text, 1, close, groups, count, gap) { return bad; }
        if gap < 0 && count != 8 { return bad; }
        if gap >= 0 && count > 7 { return bad; }
        var full: i64[8] = [0; 8];
        var k = 0;
        for g in count {
            if gap >= 0 && g == gap { k += 8 - count; }
            full[k] = groups[g];
            k += 1;
        }
        r.v6 = true;
        for g in 8 {
            r.bytes[g * 2] = (full[g] >> 8) as! u8;
            r.bytes[g * 2 + 1] = (full[g] & 255) as! u8;
        }
        r.port = port as! u16;
        return AddrResult { Err.Ok, r };
    }
    var at = 0;
    for part in 4 {
        var v = 0;
        let next = detail_parse_number(text, at, 255, v);
        if next < 0 { return bad; }
        r.bytes[part] = v as! u8;
        at = next;
        if part < 3 {
            if at >= text.len || text[at] != '.' { return bad; }
            at += 1;
        }
    }
    if at >= text.len || text[at] != ':' { return bad; }
    let end = detail_parse_number(text, at + 1, 65535, port);
    if end != text.len { return bad; }
    r.port = port as! u16;
    return AddrResult { Err.Ok, r };
}

// Starts listening on `addr`. Never waits. `backlog` is the length of the queue of connections the system holds before
// accept. Address reuse is on (so a restart does not wait out old connections), and `reuse_port` also lets several
// listeners share the port. Port 0 picks a free port; read it back with `local_addr`. The result's error is
// `Err.AddrInUse` when the port is taken, `Err.PermissionDenied` for a privileged port, or `Err.Unsupported` on Windows.
fn tcp_listen(addr: Addr, backlog: i64 = 1024, reuse_port: bool = false) -> Listen {
    if !detail_real { return detail_sim_listen(addr); }
    detail_os_ensure();
    return detail_sock_listen(addr, backlog, reuse_port);
}

// Creates an unconnected stream for `aukio::connect`; `v6` chooses the address family. Never waits. Close the stream
// yourself when the connect fails or is stopped by a timeout.
fn tcp_socket(v6: bool = false) -> Opened {
    if !detail_real { return detail_sim_socket(); }
    detail_os_ensure();
    return detail_sock_open(v6);
}

fn detail_name_result(r: i64, ip: u8[16]&, port: i64, v6: bool) -> AddrResult {
    if r < 0 { return AddrResult { detail_sock_err(r), Addr {} }; }
    return AddrResult { Err.Ok, Addr { v6, ip, port as! u16 } };
}

// The address a listener is bound to: the port a listen on port 0 was given, for one. Simulated listeners report the
// wildcard address on their port.
fn local_addr(listener: TcpListener) -> AddrResult {
    let i = detail_source_check(listener.source);
    if !detail_real { return AddrResult { Err.Ok, any_v4(detail_sources[i].fd as! u16) }; }
    var ip: u8[16] = [0; 16];
    var port = 0;
    var v6 = false;
    let r = aukio_sys::sock_name(detail_sources[i].fd, false, ip, port, v6);
    return detail_name_result(r, ip, port, v6);
}

// The address of this end of a connected stream. Not available on simulated streams (`Err.Unsupported`).
fn stream_local_addr(stream: TcpStream) -> AddrResult {
    let i = detail_source_check(stream.source);
    if !detail_real || detail_sources[i].kind != detail_SOURCE_SOCKET { return AddrResult { Err.Unsupported, Addr {} }; }
    var ip: u8[16] = [0; 16];
    var port = 0;
    var v6 = false;
    let r = aukio_sys::sock_name(detail_sources[i].fd, false, ip, port, v6);
    return detail_name_result(r, ip, port, v6);
}

// The address of the other end of a connected stream. Not available on simulated streams (`Err.Unsupported`).
fn peer_addr(stream: TcpStream) -> AddrResult {
    let i = detail_source_check(stream.source);
    if !detail_real || detail_sources[i].kind != detail_SOURCE_SOCKET { return AddrResult { Err.Unsupported, Addr {} }; }
    var ip: u8[16] = [0; 16];
    var port = 0;
    var v6 = false;
    let r = aukio_sys::sock_name(detail_sources[i].fd, true, ip, port, v6);
    return detail_name_result(r, ip, port, v6);
}

// Turns Nagle's algorithm off (`on`) or back on for a stream, so small writes go out at once. A simulated stream
// accepts the call and does nothing.
fn set_nodelay(stream: TcpStream, on: bool) -> Err {
    let i = detail_source_check(stream.source);
    if detail_sources[i].kind != detail_SOURCE_SOCKET { return Err.Ok; }
    let r = aukio_sys::sock_nodelay(detail_sources[i].fd, on);
    if r < 0 { return detail_sock_err(r); }
    return Err.Ok;
}

// Closes a stream: its peer sees end of file (or a reset when it had unread data), a task of its own waiting on it at
// that moment wakes with `Err.Closed`, and starting a call with this handle or a copy of it later stops the program. Closing does not wait: a graceful close is
// `shutdown_write`, then reading until end of file, then `close`.
fn close(stream: TcpStream&) {
    let i = detail_source_check(stream.source);
    if detail_sources[i].kind == detail_SOURCE_PIPE { detail_pipe_close(stream.source); } else { detail_sock_close(stream.source); }
    stream.source = 0;
}

// Stops listening. A task waiting in `aukio::accept` wakes with `Err.Closed`, connections still queued are dropped, and
// starting a call with the handle later stops the program.
fn close_listener(listener: TcpListener&) {
    let i = detail_source_check(listener.source);
    if detail_sources[i].kind == detail_SOURCE_SIMLISTEN { detail_sim_close_listener(listener.source); } else { detail_sock_close(listener.source); }
    listener.source = 0;
}

// Closes the writing half: the peer reads what was sent, then end of file. Writing afterwards fails with
// `Err.Closed`; reading still works.
fn shutdown_write(stream: TcpStream&) {
    let i = detail_source_check(stream.source);
    if detail_sources[i].kind == detail_SOURCE_PIPE { detail_pipe_shutdown_write(stream.source); } else { detail_sock_shutdown_write(stream.source); }
}

// One read attempt on a stream of either backend.
fn detail_stream_try_read(handle: u64, out: u8[:]) -> Io {
    let i = detail_source_check(handle);
    if detail_sources[i].kind == detail_SOURCE_PIPE { return detail_pipe_try_read(handle, out); }
    return detail_sock_try_read(handle, out);
}

// One write attempt on a stream of either backend.
fn detail_stream_try_write(handle: u64, data: const u8[:]) -> Io {
    let i = detail_source_check(handle);
    if detail_sources[i].kind == detail_SOURCE_PIPE { return detail_pipe_try_write(handle, data); }
    return detail_sock_try_write(handle, data);
}

// Closes every socket and listener that is still open, real or simulated: `shutdown` calls it last, after the tasks that
// held them are gone.
fn detail_close_all_sockets() {
    var i = 0;
    while i < detail_sources.len {
        if detail_sources[i].used {
            let kind = detail_sources[i].kind;
            let handle = detail_source_handle(i);
            if kind == detail_SOURCE_SOCKET || kind == detail_SOURCE_LISTENER { detail_sock_close(handle); }
            else if kind == detail_SOURCE_SIMLISTEN { detail_sim_close_listener(handle); }
            else if kind == detail_SOURCE_PIPE && detail_sources[i].net { detail_pipe_close(handle); }
        }
        i += 1;
    }
}
