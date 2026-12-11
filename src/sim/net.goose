namespace aukio;
import src.types.types;
import src.core.state;
import src.io.source;
import src.sim.pipe;

// The simulation backend's sockets: listeners and connections between tasks of one program, with the API and the
// failure paths of the real ones. A listener is a source of its own kind holding a queue of connections that wait to
// be accepted; `tcp_socket` and `aukio::connect` make an in-memory stream pair and queue its far end on the listener
// with the port. Addresses are ignored apart from the port: every listener is reachable on every address.

struct detail_Pending { listener: i32 = -1, stream: u64 = 0, seq: i64 = 0 }
var detail_pending:     detail_Pending[>..] = [];
var detail_pending_seq: i64                 = 0;
// The next port a listener on port 0 gets.
var detail_next_port: i64 = 49152;
// The bytes each direction of a connection holds.
var detail_sim_capacity: i64 = 16384;
// Fault rates in thousandths per operation: accept reports a shortage of descriptors, accept finds the connection
// already aborted, a connect is refused or times out; and the longest delay, in milliseconds, a connect may take.
var detail_fault_accept:  i64 = 0;
var detail_fault_abort:   i64 = 0;
var detail_fault_refuse:  i64 = 0;
var detail_fault_timeout: i64 = 0;
var detail_fault_delay:   i64 = 0;

fn detail_sim_net_reset() {
    detail_pending.clear();
    detail_pending_seq = 0;
    detail_next_port = 49152;
    detail_sim_capacity = 16384;
    detail_fault_accept = 0;
    detail_fault_abort = 0;
    detail_fault_refuse = 0;
    detail_fault_timeout = 0;
    detail_fault_delay = 0;
}

// The index of the live listener on `port`, or -1.
fn detail_sim_find_listener(port: i64) -> i64 {
    for i in detail_sources.len {
        if detail_sources[i].used && detail_sources[i].kind == detail_SOURCE_SIMLISTEN && detail_sources[i].fd == port { return i; }
    }
    return -1;
}

fn detail_sim_listen(addr: Addr) -> Listen {
    var port: i64 = addr.port;
    if port == 0 {
        while detail_sim_find_listener(detail_next_port) >= 0 { detail_next_port += 1; }
        port = detail_next_port;
        detail_next_port += 1;
    } else if detail_sim_find_listener(port) >= 0 {
        return Listen { Err.AddrInUse, TcpListener {} };
    }
    let i = detail_source_alloc(detail_SOURCE_SIMLISTEN, 0);
    detail_sources[i].fd = port;
    detail_sources[i].net = true;
    return Listen { Err.Ok, TcpListener { detail_source_handle(i) } };
}

// An unconnected stream: a pipe end with no peer and no inbox yet.
fn detail_sim_socket() -> Opened {
    let i = detail_source_alloc(detail_SOURCE_PIPE, 0);
    detail_sources[i].net = true;
    return Opened { Err.Ok, TcpStream { detail_source_handle(i) } };
}

// How long the next connect takes, in nanoseconds: 0 without the delay fault.
fn detail_sim_connect_delay() -> i64 {
    if detail_fault_delay <= 0 { return 0; }
    return detail_rand_below(detail_fault_delay + 1) * 1000000;
}

// Connects the unconnected stream to the listener on `addr.port`: `Refused` when there is none, a fault may refuse or
// time out the attempt, and otherwise the far end of a new pair waits on the listener's queue.
fn detail_sim_connect(handle: u64, addr: Addr) -> Err {
    let i = detail_source_check(handle);
    if detail_pipes[detail_pi(i)].peer >= 0 || detail_pipes[detail_pi(i)].chunk >= 0 { return Err.Invalid; }
    if detail_chance(detail_fault_refuse) { return Err.Refused; }
    if detail_chance(detail_fault_timeout) { return Err.TimedOut; }
    let l = detail_sim_find_listener(addr.port);
    if l < 0 { return Err.Refused; }
    let far = detail_source_alloc(detail_SOURCE_PIPE, detail_WRITABLE);
    detail_sources[far].net = true;
    detail_pipes[detail_pi(far)].peer = i as i32;
    detail_pipes[detail_pi(i)].peer = far as i32;
    detail_pipes[detail_pi(i)].chunk = detail_chunk_alloc(detail_sim_capacity);
    detail_pipes[detail_pi(far)].chunk = detail_chunk_alloc(detail_sim_capacity);
    detail_sources[i].connected = true;
    detail_sources[far].connected = true;
    detail_source_update(i, detail_WRITABLE, 0);
    var slot = -1;
    for k in detail_pending.len { if detail_pending[k].listener < 0 { slot = k; break; } }
    if slot < 0 {
        detail_pending.push(detail_Pending {});
        slot = detail_pending.len - 1;
    }
    detail_pending[slot] = detail_Pending { l as i32, detail_source_handle(far), detail_pending_seq };
    detail_pending_seq += 1;
    detail_source_update(l, detail_READABLE, 0);
    return Err.Ok;
}

// The queued connection of listener `l` that arrived first, or -1.
fn detail_sim_oldest(l: i64) -> i64 {
    var best = -1;
    for k in detail_pending.len {
        if detail_pending[k].listener == l as i32 && (best < 0 || detail_pending[k].seq < detail_pending[best].seq) { best = k; }
    }
    return best;
}

// One accept attempt on a simulated listener, with the same results as a real one.
fn detail_sim_try_accept(handle: u64) -> Accepted {
    let i = detail_source_check(handle);
    detail_require(detail_sources[i].kind == detail_SOURCE_SIMLISTEN, "aukio::accept: not a listener");
    for attempt in 16 {
        let k = detail_sim_oldest(i);
        if k < 0 {
            detail_source_update(i, 0, detail_READABLE);
            return Accepted { Err.Again, TcpStream {} };
        }
        if detail_chance(detail_fault_accept) { return Accepted { Err.TooManyFiles, TcpStream {} }; }
        let stream = detail_pending[k].stream;
        detail_pending[k].listener = -1;
        if detail_chance(detail_fault_abort) {
            // The peer gave up before accept: the connection is dropped and the next one is tried.
            detail_pipe_close(stream);
        } else {
            return Accepted { Err.Ok, TcpStream { stream } };
        }
    }
    return Accepted { Err.Again, TcpStream {} };
}

// Closes a listener: connections still waiting are dropped, so their clients see the stream end.
fn detail_sim_close_listener(handle: u64) {
    let i = detail_source_check(handle);
    for k in detail_pending.len {
        if detail_pending[k].listener == i as i32 {
            detail_pending[k].listener = -1;
            detail_pipe_close(detail_pending[k].stream);
        }
    }
    detail_source_update(i, detail_FAILED, 0);
    detail_source_release(i);
}
