namespace aukio;

// Networking types. There are no sockets yet: every operation reports `Err.Unsupported`, which is enough for
// the echo server example to compile and run.

// An IPv4 address and port.
struct Addr { ip: u32, port: u16 }
// A connected stream. `id` is -1 when it is closed.
struct TcpStream { id: i64 = -1 }
// A socket listening for connections.
struct TcpListener { id: i64 = -1 }
// What `tcp_listen` returns: the error and, when it is `Err.Ok`, the listener.
struct Listen { err: Err, listener: TcpListener }
// What `aukio_accept` returns: the error and, when it is `Err.Ok`, the new stream.
struct Accept { err: Err, stream: TcpStream }
// What `aukio_read` and `aukio_write_all` return: the error and the number of bytes moved.
struct IoResult { err: Err, n: i64 }

// The wildcard IPv4 address on `port`.
fn any_v4(port: u16) -> Addr { return Addr { 0, port }; }

// Starts listening. Never waits.
fn tcp_listen(addr: Addr) -> Listen { return Listen { Err.Unsupported, TcpListener {} }; }

// Closes a stream.
fn close(stream: TcpStream&) { stream.id = -1; }
