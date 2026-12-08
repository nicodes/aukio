namespace aukio;

// Networking types. The sockets themselves arrive with the TCP milestone; in this skeleton every operation
// reports `Err.Unsupported`, which is enough for the documented echo server to compile and run.
struct Addr { ip: u32, port: u16 }
struct TcpStream { id: i64 = -1 }
struct TcpListener { id: i64 = -1 }
struct Listen { err: Err, listener: TcpListener }
struct Accept { err: Err, stream: TcpStream }
struct IoResult { err: Err, n: i64 }

// The wildcard IPv4 address on `port`.
fn any_v4(port: u16) -> Addr { return Addr { 0, port }; }

// Starts listening. Never waits.
fn tcp_listen(addr: Addr) -> Listen { return Listen { Err.Unsupported, TcpListener {} }; }

// Closes a stream.
fn close(stream: TcpStream&) { stream.id = -1; }
