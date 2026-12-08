namespace aukio;
import src.types.types;
import src.core.state;
import src.io.source;

// Streams and addresses. The only streams until the operating-system backends land are the simulation backend's
// in-memory pipes (`aukio_testing::pipe`); sockets report `Err.Unsupported`.

// An IPv4 address and port.
struct Addr { ip: u32, port: u16 }
// A connected stream: the reactor source behind it, with its generation. The source is 0 once the stream is closed.
struct TcpStream { source: u64 = 0 }
// A socket listening for connections.
struct TcpListener { id: i64 = -1 }
// What `tcp_listen` returns: the error and, when it is `Err.Ok`, the listener.
struct Listen { err: Err, listener: TcpListener }
// What `aukio_accept` returns: the error and, when it is `Err.Ok`, the new stream.
struct Accepted { err: Err, stream: TcpStream }

// The wildcard IPv4 address on `port`.
fn any_v4(port: u16) -> Addr { return Addr { 0, port }; }

// Starts listening. Never waits. Sockets are not implemented yet: the result is `Err.Unsupported`.
fn tcp_listen(addr: Addr) -> Listen { return Listen { Err.Unsupported, TcpListener {} }; }

// Closes a stream: its peer sees end of file, its own waiting tasks are woken, and any later use of this handle or a
// copy of it stops the program.
fn close(stream: TcpStream&) {
    detail_pipe_close(stream.source);
    stream.source = 0;
}

// Closes the writing half: the peer reads what was sent, then end of file. Writing afterwards fails with
// `Err.Closed`.
fn shutdown_write(stream: TcpStream&) {
    detail_pipe_shutdown_write(stream.source);
}
