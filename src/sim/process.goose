namespace aukio;
import src.types.types;
import src.time.clock;
import src.time.wheel;
import src.core.state;
import src.io.source;
import src.io.arena;
import src.sim.pipe;
import src.proc.command;
import src.proc.pipe;
import src.proc.process;

// The simulation backend's child processes: scripts. A test registers a script for a program name
// (`aukio_testing::script`) with output to write at virtual times, an exit, and how it answers a terminate request;
// `aukio::spawn_process` under the simulation starts the next unused script for the command's program. Its standard
// streams and extra pipes are in-memory pipes; what the parent writes to it is recorded as it arrives. Timers of their
// own kind drive the output and the exit, so the run is the same for the same seed.

// One end the scripted child holds: the descriptor it is in the child, the in-memory pipe end, and for an input end
// the recorded bytes (an arena chunk) and whether the parent closed it.
struct detail_SimEnd { fd: i32 = 0, handle: u64 = 0, input: bool = false, off: i64 = -1, cap: i64 = 0, len: i64 = 0, closed: bool = false }

struct detail_Script {
    name_off:    i64  = -1,
    name_cap:    i64  = 0,
    name_len:    i64  = 0,
    started:     bool = false,
    ended:       bool = false,
    record:      i64  = -1,
    ignore_term: bool = false,
    eof_exit:    bool = false,
    eof_code:    i32  = 0,
    exit_ms:     i64  = -1,
    exit_code:   i32  = 0,
    exit_timer:  i32  = -1,
    args_off:    i64  = -1,
    args_cap:    i64  = 0,
    args_len:    i64  = 0,
    // Outputs waiting for room in a full pipe: a blocked writer reads no input and cannot exit.
    blocked:    i64                 = 0,
    exit_waits: bool                = false,
    ends:       detail_SimEnd[..11] = [],
}

// One piece of scripted output: `len` bytes at `off` in the arena, for descriptor `fd`, `at_ms` after the start.
struct detail_SimOut {
    script:  i32  = -1,
    at_ms:   i64  = 0,
    fd:      i32  = 1,
    off:     i64  = -1,
    cap:     i64  = 0,
    len:     i64  = 0,
    timer:   i32  = -1,
    blocked: bool = false,
}

var detail_scripts:  detail_Script[>..] = [];
var detail_sim_outs: detail_SimOut[>..] = [];
// The token of a script's exit timer: the event number that is no output.
let detail_SIM_EXIT_EVENT: u64 = 4294967295;

fn detail_sim_proc_reset() {
    detail_scripts.clear();
    detail_sim_outs.clear();
}

fn detail_script_name(s: i64) -> const u8[:] {
    let sc .= detail_scripts[s];
    if sc.name_len == 0 { return detail_arena[0..0]; }
    return detail_arena[sc.name_off..sc.name_off + sc.name_len];
}

fn detail_same(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for k in a.len { if a[k] != b[k] { return false; } }
    return true;
}

// Whether a script is registered for `name`, started or not: what `find_program` reports under the simulation.
fn detail_sim_script_exists(name: const u8[:]) -> bool {
    for s in detail_scripts.len { if detail_same(detail_script_name(s), name) { return true; } }
    return false;
}

// Registers a script and returns its index.
fn detail_sim_script_new(program: const u8[:]) -> i64 {
    detail_scripts.push(detail_Script {});
    let s = detail_scripts.len - 1;
    if program.len > 0 {
        let cap = detail_arena_cap(program.len);
        let off = detail_arena_alloc(cap);
        copy_bytes(detail_arena[off..off + program.len], program);
        detail_scripts[s].name_off = off;
        detail_scripts[s].name_cap = cap;
        detail_scripts[s].name_len = program.len;
    }
    return s;
}

fn detail_sim_out_add(s: i64, at_ms: i64, fd: i32, data: const u8[:]) {
    var o = detail_SimOut { s as i32, at_ms, fd, -1, 0, data.len, -1, false };
    if data.len > 0 {
        o.cap = detail_arena_cap(data.len);
        o.off = detail_arena_alloc(o.cap);
        copy_bytes(detail_arena[o.off..o.off + data.len], data);
    }
    detail_sim_outs.push(o);
}

// The end of script `s` for descriptor `fd`, or -1.
fn detail_sim_end(s: i64, fd: i32) -> i64 {
    let sc .= detail_scripts[s];
    for k in sc.ends.len { if sc.ends[k].fd == fd { return k; } }
    return -1;
}

// Starts the next unused script for the command's program, as `aukio::spawn_process` does on the simulation backend.
fn detail_sim_spawn(ci: i64) -> Spawned {
    var made: u64[..3] = [];
    var ends: i64[..3] = [];
    let program = detail_cmd_program(detail_cmd_bytes(ci));
    var s: i64 = -1;
    for k in detail_scripts.len {
        if !detail_scripts[k].started && detail_same(detail_script_name(k), program) { s = k; break; }
    }
    if s < 0 { return detail_spawn_fail(ci, made, ends, Err.NotFound); }
    // The arguments, one per line, for `aukio_testing::script_args`.
    {
        let bytes = detail_cmd_bytes(ci);
        var text: u8[>..] = [];
        var at = 0;
        var tag: u8 = 0;
        var from = 0;
        var to = 0;
        loop {
            at = detail_cmd_next(bytes, at, tag, from, to);
            if at < 0 { break; }
            if tag == detail_TAG_ARG {
                text.append(bytes[from..to]);
                text.push('\n');
            }
        }
        if text.len > 0 {
            let cap = detail_arena_cap(text.len);
            let off = detail_arena_alloc(cap);
            copy_bytes(detail_arena[off..off + text.len], text);
            detail_scripts[s].args_off = off;
            detail_scripts[s].args_cap = cap;
            detail_scripts[s].args_len = text.len;
        }
    }
    var std_pipes: u64[3] = [0, 0, 0];
    for k in 3 {
        if detail_cmds[ci].stdio[k] == 1 {
            var a: u64 = 0;
            var b: u64 = 0;
            detail_pipe_open(detail_sim_capacity, a, b);
            std_pipes[k] = a;
            detail_sim_take_end(s, k as i32, b, k == 0);
        }
    }
    for x in detail_cmds[ci].extras { detail_sim_take_end(s, x.child_fd, x.child_end as! u64, x.to_child); }
    let pi = detail_proc_alloc();
    let w = detail_source_alloc(detail_SOURCE_SIMPROC, 0);
    {
        let p .= detail_procs[pi];
        p.sim = true;
        p.sys = s;
        p.pid = 1000 + s;
        p.watch = detail_source_handle(w);
        for k in 3 { if std_pipes[k] != 0 { p.pipes.push(std_pipes[k]); } }
        for x in detail_cmds[ci].extras { p.pipes.push(x.source); }
    }
    {
        let sc .= detail_scripts[s];
        sc.started = true;
        sc.record = pi;
    }
    detail_cmd_release(ci);
    // The timers that play the script, relative to now.
    for o in detail_sim_outs.len {
        if detail_sim_outs[o].script == s as i32 {
            let due = detail_now_ns + detail_sim_outs[o].at_ms * 1000000;
            detail_sim_outs[o].timer = detail_timer_add(due, ((s as u64) << 32) | (o as u64), detail_TIMER_SIM_CHILD);
        }
    }
    if detail_scripts[s].exit_ms >= 0 {
        let due = detail_now_ns + detail_scripts[s].exit_ms * 1000000;
        detail_scripts[s].exit_timer = detail_timer_add(due, ((s as u64) << 32) | detail_SIM_EXIT_EVENT, detail_TIMER_SIM_CHILD);
    }
    let child = Child { detail_proc_handle(pi), Pipe { std_pipes[0] }, Pipe { std_pipes[1] }, Pipe { std_pipes[2] } };
    return Spawned { Err.Ok, child };
}

// Gives the child's end `handle` of a pipe to script `s` as descriptor `fd`; an input end records what it is sent.
fn detail_sim_take_end(s: i64, fd: i32, handle: u64, input: bool) {
    detail_scripts[s].ends.push(detail_SimEnd { fd, handle, input, -1, 0, 0, false });
    if input { detail_pipes[detail_sources[detail_source_check(handle)].aux as i64].sink = s as i32; }
}

// A scripted child's timer fired: write a piece of output, or end it.
fn detail_sim_child_timer(token: u64) {
    let s = (token >> 32) as i64;
    let ev = token & 4294967295;
    if s >= detail_scripts.len || detail_scripts[s].ended { return; }
    if ev == detail_SIM_EXIT_EVENT {
        detail_scripts[s].exit_timer = -1;
        if detail_scripts[s].blocked > 0 {
            // A process blocked writing to a full pipe cannot exit: it exits once its output is read.
            detail_scripts[s].exit_waits = true;
            return;
        }
        detail_sim_exit(s, detail_scripts[s].exit_code, 0);
        return;
    }
    let o = ev as i64;
    detail_sim_outs[o].timer = -1;
    let k = detail_sim_end(s, detail_sim_outs[o].fd);
    var done = true;
    if k >= 0 && detail_source_live(detail_scripts[s].ends[k].handle) && detail_sim_outs[o].len > 0 {
        let handle = detail_scripts[s].ends[k].handle;
        let out = detail_sim_outs[o];
        let r = detail_pipe_try_write(handle, detail_arena[out.off..out.off + out.len]);
        if (r.err == Err.Ok || r.err == Err.Again) && r.n < out.len {
            // The parent has not read enough yet: the rest follows a millisecond later, as a blocked writer would.
            detail_sim_outs[o].off += r.n;
            detail_sim_outs[o].len -= r.n;
            detail_sim_outs[o].timer = detail_timer_add(detail_now_ns + 1000000, token, detail_TIMER_SIM_CHILD);
            done = false;
        }
    }
    if !done && !detail_sim_outs[o].blocked {
        detail_sim_outs[o].blocked = true;
        detail_scripts[s].blocked += 1;
    }
    if done && detail_sim_outs[o].blocked {
        detail_sim_outs[o].blocked = false;
        detail_scripts[s].blocked -= 1;
        if detail_scripts[s].blocked == 0 { detail_sim_unblocked(s); }
    }
}

// Script `s` is no longer blocked on output: it reads the input that waited for it, and exits if its exit came due.
fn detail_sim_unblocked(s: i64) {
    for j in detail_scripts[s].ends.len {
        let e = detail_scripts[s].ends[j];
        if e.input && detail_source_live(e.handle) { detail_sim_child_drain(s, e.handle); }
    }
    if detail_scripts[s].exit_waits {
        detail_scripts[s].exit_waits = false;
        let sc .= detail_scripts[s];
        if sc.exit_timer >= 0 { detail_timer_remove(sc.exit_timer); }
        sc.exit_timer = detail_timer_add(detail_now_ns, ((s as u64) << 32) | detail_SIM_EXIT_EVENT, detail_TIMER_SIM_CHILD);
    }
}

// Records what the parent wrote to an input end of script `s`: the end's inbox is drained into its record at once,
// unless the script is blocked writing output, as a real child that waits for its reader reads no input meanwhile;
// then the bytes stay in the bounded pipe and the parent's writes wait when it is full.
fn detail_sim_child_drain(s: i64, handle: u64) {
    if s >= detail_scripts.len { return; }
    if detail_scripts[s].blocked > 0 && !detail_scripts[s].ended { return; }
    var k: i64 = -1;
    for j in detail_scripts[s].ends.len { if detail_scripts[s].ends[j].handle == handle { k = j; } }
    if k < 0 { return; }
    var chunk: u8[4096] = [0; 4096];
    loop {
        let r = detail_pipe_try_read(handle, chunk);
        if r.err != Err.Ok || r.n == 0 { return; }
        let e .= detail_scripts[s].ends[k];
        if e.len + r.n > e.cap {
            let cap = detail_arena_cap(max(e.len + r.n, 256));
            let off = detail_arena_alloc(cap);
            if e.len > 0 { copy_bytes(detail_arena[off..off + e.len], detail_arena[e.off..e.off + e.len]); }
            detail_arena_release(e.off, e.cap);
            e.off = off;
            e.cap = cap;
        }
        copy_bytes(detail_arena[e.off + e.len..e.off + e.len + r.n], chunk[..r.n]);
        e.len += r.n;
    }
}

// The parent closed an input end of script `s`; a script that ends on end of input ends now.
fn detail_sim_child_eof(s: i64, handle: u64) {
    if s >= detail_scripts.len { return; }
    for j in detail_scripts[s].ends.len {
        if detail_scripts[s].ends[j].handle == handle { detail_scripts[s].ends[j].closed = true; }
    }
    if detail_scripts[s].eof_exit && detail_scripts[s].ends.len > 0 && detail_scripts[s].ends[0].fd == 0 &&
       detail_scripts[s].ends[0].handle == handle && !detail_scripts[s].ended {
        // The exit happens on the clock's current reading, through the exit timer, not inside the parent's close.
        let sc .= detail_scripts[s];
        sc.exit_code = sc.eof_code;
        if sc.exit_timer >= 0 { detail_timer_remove(sc.exit_timer); }
        sc.exit_timer = detail_timer_add(detail_now_ns, ((s as u64) << 32) | detail_SIM_EXIT_EVENT, detail_TIMER_SIM_CHILD);
    }
}

// Ends script `s` (a natural exit waits for blocked output to be read first; a signal does not): its pending output is
// dropped, its ends of the pipes close (the parent reads the end of each
// stream), and the parent's record learns the exit.
fn detail_sim_exit(s: i64, code: i32, signal: i32) {
    if detail_scripts[s].ended { return; }
    detail_scripts[s].ended = true;
    for o in detail_sim_outs.len {
        if detail_sim_outs[o].script == s as i32 && detail_sim_outs[o].timer >= 0 {
            detail_timer_remove(detail_sim_outs[o].timer);
            detail_sim_outs[o].timer = -1;
        }
    }
    if detail_scripts[s].exit_timer >= 0 {
        detail_timer_remove(detail_scripts[s].exit_timer);
        detail_scripts[s].exit_timer = -1;
    }
    for j in detail_scripts[s].ends.len {
        let e = detail_scripts[s].ends[j];
        if e.input && detail_source_live(e.handle) { detail_sim_child_drain(s, e.handle); }
        if detail_source_live(e.handle) {
            // A closed input end no longer sinks; the parent's next write finds the pipe closed.
            detail_pipes[detail_sources[detail_source_check(e.handle)].aux as i64].sink = -1;
            detail_pipe_close(e.handle);
        }
    }
    let r = detail_scripts[s].record;
    if r >= 0 && r < detail_procs.len && detail_procs[r].used && detail_procs[r].sim && detail_procs[r].sys == s {
        detail_proc_ended(r, code, signal);
    }
}

// Aukio asked scripted child `s` (record `record`) to stop: a kill ends it at once; a terminate ends it unless the
// script ignores terminate requests.
fn detail_sim_child_signal(s: i64, record: i64, sig: i32) {
    if s < 0 || s >= detail_scripts.len { return; }
    if sig == 15 && detail_scripts[s].ignore_term { return; }
    detail_sim_exit(s, -1, sig);
}

// The record of scripted child `s` is released; it has ended by then.
fn detail_sim_child_release(s: i64) {
    if s < 0 || s >= detail_scripts.len { return; }
    detail_scripts[s].record = -1;
}

// What script `s` received on descriptor `fd`.
fn detail_sim_input(s: i64, fd: i32) -> const u8[:] {
    let k = detail_sim_end(s, fd);
    if k < 0 { return detail_arena[0..0]; }
    let e = detail_scripts[s].ends[k];
    if e.len == 0 { return detail_arena[0..0]; }
    return detail_arena[e.off..e.off + e.len];
}
