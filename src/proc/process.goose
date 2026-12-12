namespace aukio;
import os;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.arena;
import src.io.os;
import src.io.sock;
import src.sim.pipe;
import src.proc.command;
import src.proc.pipe;

// Child processes, part three: starting them, their exit, stopping them and cleaning up. The runtime keeps one record
// per child; `Child` names it with a generation, so a stale copy of a released child stops the program. The exit is a
// source of its own (kind PROC on the operating-system backend, SIMPROC under the simulation) that `aukio::wait_child`
// waits on, armed only while a task waits: Linux watches a pidfd in epoll, macOS a kqueue process filter, and Windows
// the process handle in its wait set.
//
// Every child starts in a process group of its own, as the leader of a new session on Linux and macOS (so it has no
// controlling terminal and cannot open the parent's) and in a job object on Windows that kills the whole tree when it
// closes. When Aukio sees a child end, it kills whatever the child left in its group or job before reaping it, so a
// child's own children do not outlive it, and no zombie is left behind.

// A started child process: the record, and the parent's ends of the standard streams that are pipes (a `Pipe` whose
// source is 0 for a stream that is not). A flat value: copies name the same child.
struct Child { process: u64 = 0, stdin: Pipe = Pipe {}, stdout: Pipe = Pipe {}, stderr: Pipe = Pipe {} }

// What `aukio::spawn_process` returns: the error and, when it is `Err.Ok`, the child.
struct Spawned { err: Err, child: Child }

// How a child ended, from `aukio::wait_child`, `aukio::try_wait` and `aukio::stop_child`. With `Err.Ok`: `signal` is 0
// and `code` the exit code when the child exited by itself, or `signal` is the signal that ended it and `code` is -1
// (on Windows, where there are no signals, a child ended by `aukio::terminate_child` or `aukio::kill_child` reports 15
// or 9). `Err.Again` from `try_wait` while it runs; `Err.Cancelled` when the waiting task was asked to stop.
// `Err.Os { 10 }` (ECHILD) on Linux and macOS when the exit status was taken by someone else, which happens when the
// program sets SIGCHLD to be ignored after the runtime started (the runtime resets an inherited "ignore" at start):
// the child has ended, its status is unknown, and it is never signalled again.
struct Exit { err: Err = Err.Ok, code: i32 = 0, signal: i32 = 0 }

// One mapping of the child's descriptors, for the backend: descriptor `child_fd` gets the null device (mode 0), the
// child's end `end` of a pipe (mode 1), or the parent's own stream (mode 2).
struct detail_Map { child_fd: i32 = 0, mode: u8 = 0, end: i64 = -1 }

struct detail_Proc {
    used:       bool = false,
    generation: u32  = 1,
    next_free:  i32  = -1,
    // The backend's process index (the script index under the simulation), the process id, and the exit source.
    sys:   i64 = -1,
    pid:   i64 = 0,
    watch: u64 = 0,
    // Set once the exit was seen and the process reaped.
    done:   bool = false,
    code:   i32  = 0,
    signal: i32  = 0,
    // The strongest stop Aukio asked for: 0, 15 (terminate) or 9 (kill).
    asked: i32  = 0,
    sim:   bool = false,
    // The parent's ends of every pipe of the child, closed by `release_child` when still open.
    pipes: u64[..11] = [],
}

var detail_procs:      detail_Proc[>..] = [];
var detail_proc_free:  i32              = -1;
var detail_proc_count: i64              = 0;

fn detail_proc_handle(i: i64) -> u64 { return ((detail_procs[i].generation as u64) << 32) | (i as u64); }

// The index a child names; stops the program when the child was released.
fn detail_proc_check(child: Child) -> i64 {
    detail_require(child.process != 0, "aukio: an empty or released child was used");
    let i = (child.process & 4294967295) as i64;
    detail_require(i < detail_procs.len && detail_procs[i].used && detail_procs[i].generation == ((child.process >> 32) as! u32),
                   "aukio: a released child was used");
    return i;
}

fn detail_proc_alloc() -> i64 {
    var i = detail_proc_free;
    if i >= 0 {
        detail_proc_free = detail_procs[i as i64].next_free;
    } else {
        detail_procs.push(detail_Proc {});
        i = (detail_procs.len - 1) as i32;
    }
    let p .= detail_procs[i as i64];
    p.used = true;
    p.next_free = -1;
    p.sys = -1;
    p.pid = 0;
    p.watch = 0;
    p.done = false;
    p.code = 0;
    p.signal = 0;
    p.asked = 0;
    p.sim = false;
    p.pipes.clear();
    detail_proc_count += 1;
    return i;
}

fn detail_proc_free_record(i: i64) {
    let p .= detail_procs[i];
    p.used = false;
    p.generation += 1;
    if p.generation == 0 { p.generation = 1; }
    p.pipes.clear();
    p.next_free = detail_proc_free;
    detail_proc_free = i as i32;
    detail_proc_count -= 1;
}

// The simulation reports that scripted child `i` ended.
fn detail_proc_ended(i: i64, code: i32, signal: i32) {
    let p .= detail_procs[i];
    if p.done { return; }
    p.done = true;
    p.code = code;
    p.signal = signal;
    if detail_source_live(p.watch) { detail_source_update(detail_source_check(p.watch), detail_READABLE, 0); }
}

// Checks a command's packed records before anything starts: no NUL byte anywhere, and environment names that are not
// empty and hold no `=`.
fn detail_cmd_valid(bytes: const u8[:]) -> bool {
    var at = 0;
    var tag: u8 = 0;
    var from = 0;
    var to = 0;
    loop {
        at = detail_cmd_next(bytes, at, tag, from, to);
        if at < 0 { return true; }
        var k = from;
        while k < to { if bytes[k] == 0 { return false; } k += 1; }
        if tag == detail_TAG_PROGRAM && to == from { return false; }
        if tag == detail_TAG_SET || tag == detail_TAG_REMOVE {
            if to == from { return false; }
            var j = from;
            while j < to { if bytes[j] == '=' { return false; } j += 1; }
        }
    }
}

// The program text of a command (its first record).
fn detail_cmd_program(bytes: const u8[:]) -> const u8[:] {
    var tag: u8 = 0;
    var from = 0;
    var to = 0;
    detail_cmd_next(bytes, 0, tag, from, to);
    return bytes[from..to];
}

// True for a Windows batch file, which `cmd.exe` would parse with rules of its own: Aukio does not start one directly.
fn detail_is_batch(full: const u8[:]) -> bool {
    // Windows drops trailing dots and spaces from a file name, so `x.bat.` and `x.bat ` are batch files too.
    var n = full.len;
    while n > 0 && (full[n - 1] == '.' || full[n - 1] == ' ') { n -= 1; }
    let path = full[..n];
    if path.len < 4 || path[path.len - 4] != '.' { return false; }
    var e: u8[3] = [0; 3];
    for k in 3 {
        var c = path[path.len - 3 + k];
        if c >= 'A' && c <= 'Z' { c += 32; }
        e[k] = c;
    }
    return (e[0] == 'b' && e[1] == 'a' && e[2] == 't') || (e[0] == 'c' && e[1] == 'm' && e[2] == 'd');
}

// The last directory the command sets, or nothing.
fn detail_cmd_dir(bytes: const u8[:]) -> const u8[:] {
    var at = 0;
    var tag: u8 = 0;
    var from = 0;
    var to = 0;
    var df = 0;
    var dt = 0;
    loop {
        at = detail_cmd_next(bytes, at, tag, from, to);
        if at < 0 { break; }
        if tag == detail_TAG_DIR {
            df = from;
            dt = to;
        }
    }
    return bytes[df..dt];
}

// Undoes a start that failed: the parent's ends close, the child's ends close, the command is used up.
fn detail_spawn_fail(i: i64, made: const u64[:], ends: const i64[:], err: Err) -> Spawned {
    for h in made { if detail_source_live(h) { detail_pipe_close_any(h); } }
    for e in ends { detail_child_end_close(e); }
    for x in detail_cmds[i].extras {
        if detail_source_live(x.source) { detail_pipe_close_any(x.source); }
        detail_child_end_close(x.child_end);
    }
    detail_cmd_release(i);
    return Spawned { err, Child {} };
}

// Starts a child process from `cmd` and uses the command up (later use of it stops the program). Returns at once with
// the child running; it never waits for the child. Program lookup is described at `aukio::command`. The child starts in
// a new session and process group (a job object on Windows), with the signal mask and signal dispositions the program
// started with, only its own standard streams and extra pipes inherited, and, on Linux, the request to be killed if the
// parent dies. On Windows a child that inherits none of the parent's streams also gets no console of the parent's, so
// it cannot write onto the parent's window. `Err.NotFound` when the program is not there, `Err.PermissionDenied` when
// it cannot be run, `Err.Invalid` for a NUL byte in an argument, an empty program or an environment name that is empty
// or holds `=`, `Err.Unsupported` for a Windows batch file (start `cmd.exe /c` yourself), or the system's error. Under
// the simulation backend the child is the next script registered for the program's name (`aukio_testing::script`).
fn spawn_process(cmd: Command&) -> Spawned {
    let i = detail_cmd_check(cmd);
    cmd.id = 0;
    var made: u64[..3] = [];
    var ends: i64[..3] = [];
    let bytes = detail_cmd_bytes(i);
    if !detail_cmd_valid(bytes) { return detail_spawn_fail(i, made, ends, Err.Invalid); }
    if !detail_real { return detail_sim_spawn(i); }
    detail_os_ensure();
    detail_proc_reap_orphans();
    // Look the program up the way the child's PATH says.
    var search: u8[>..] = [];
    let have = detail_search_path(bytes, search);
    var path: u8[4096] = [0; 4096];
    let found = detail_find_in(detail_cmd_program(bytes), search, have, path[..4095]);
    if found.err != Err.Ok {
        let e = if found.err == Err.Invalid { Err.Invalid } else { Err.NotFound };
        return detail_spawn_fail(i, made, ends, e);
    }
    if aukio_sys::WINDOWS_PATHS && detail_is_batch(path[..found.n]) { return detail_spawn_fail(i, made, ends, Err.Unsupported); }
    // A working directory that does not exist is the command's fault, not a missing program.
    let dir = detail_cmd_dir(bytes);
    if dir.len > 0 && !is_dir(dir) { return detail_spawn_fail(i, made, ends, Err.Invalid); }
    // The standard streams: pipes are made now; the null device and inheritance are the backend's.
    var maps:      detail_Map[..11] = [];
    var std_pipes: u64[3]           = [0, 0, 0];
    for k in 3 {
        let mode = detail_cmds[i].stdio[k];
        if mode == 1 {
            var parent: u64 = 0;
            var end:    i64 = -1;
            let r = detail_ospipe_open(k != 0, parent, end);
            if r != Err.Ok { return detail_spawn_fail(i, made, ends, r); }
            made.push(parent);
            ends.push(end);
            std_pipes[k] = parent;
            maps.push(detail_Map { k as i32, 1, end });
        } else {
            maps.push(detail_Map { k as i32, mode, -1 });
        }
    }
    for x in detail_cmds[i].extras { maps.push(detail_Map { x.child_fd, 1, x.child_end }); }
    var sys: i64 = -1;
    var pid: i64 = 0;
    let r = aukio_sys::spawn(bytes, path[..found.n + 1], maps, sys, pid);
    if r < 0 { return detail_spawn_fail(i, made, ends, detail_sock_err(r)); }
    // The child holds its ends now; the parent's copies go.
    for e in ends { aukio_sys::child_end_close(e); }
    let pi = detail_proc_alloc();
    let w = detail_source_alloc(detail_SOURCE_PROC, 0);
    detail_sources[w].fd = sys;
    {
        let p .= detail_procs[pi];
        p.sys = sys;
        p.pid = pid;
        p.watch = detail_source_handle(w);
        for h in made { p.pipes.push(h); }
    }
    for x in detail_cmds[i].extras {
        aukio_sys::child_end_close(x.child_end);
        detail_procs[pi].pipes.push(x.source);
    }
    detail_cmd_release(i);
    let child = Child { detail_proc_handle(pi), Pipe { std_pipes[0] }, Pipe { std_pipes[1] }, Pipe { std_pipes[2] } };
    return Spawned { Err.Ok, child };
}

// The operating system's process id of the child (under the simulation, a number counted from 1000).
fn child_id(child: Child) -> i64 { return detail_procs[detail_proc_check(child)].pid; }

// The exit source a task waits on for `wait_child`.
fn detail_proc_watch(child: Child) -> u64 { return detail_procs[detail_proc_check(child)].watch; }

// Whether the child has ended, without waiting: its `Exit` once it has (it is reaped then, and its group or job is
// cleared of anything it left running), `Err.Again` while it runs. Can be called any number of times; the result stays.
fn try_wait(child: Child) -> Exit {
    let i = detail_proc_check(child);
    return detail_proc_poll(i);
}

fn detail_proc_poll(i: i64) -> Exit {
    let p .= detail_procs[i];
    if p.done { return Exit { Err.Ok, p.code, p.signal }; }
    if p.sim { return Exit { Err.Again, 0, 0 }; }
    var code:   i32 = 0;
    var signal: i32 = 0;
    let r = aukio_sys::proc_poll(p.sys, p.asked, code, signal);
    if r == 0 { return Exit { Err.Again, 0, 0 }; }
    if r < 0 { return Exit { detail_sock_err(r), 0, 0 }; }
    p.done = true;
    p.code = code;
    p.signal = signal;
    return Exit { Err.Ok, code, signal };
}

// Asks the child and everything in its process group to stop (SIGTERM). A child may catch or ignore it; follow with
// `aukio::kill_child`, or use `aukio::stop_child`, which does both. On Windows there is no such request, so this ends the
// child's job at once, as `kill_child` does. `Err.Ok` also when the child has already ended. Never waits.
fn terminate_child(child: Child) -> Err { return detail_proc_signal(detail_proc_check(child), 15); }

// Ends the child and everything in its process group (SIGKILL; the whole job on Windows) at once. Never waits; the
// exit is reported by `aukio::wait_child` or `aukio::try_wait` as usual.
fn kill_child(child: Child) -> Err { return detail_proc_signal(detail_proc_check(child), 9); }

fn detail_proc_signal(i: i64, sig: i32) -> Err {
    let p .= detail_procs[i];
    if p.done { return Err.Ok; }
    if sig > p.asked { p.asked = sig; }
    if p.sim {
        detail_sim_child_signal(p.sys, i, sig);
        return Err.Ok;
    }
    let r = aukio_sys::proc_signal(p.sys, sig);
    if r < 0 { return detail_sock_err(r); }
    return Err.Ok;
}

// Frees the runtime's record of a child. A child still running is killed with its group or job first. Every pipe of
// the child that is still open in the parent, extra pipes included, is closed. Never waits: on Linux and macOS a killed
// child that has not ended yet is reaped by the runtime's loop once it has, so it never stays a zombie. Later use of the
// handle or a copy stops the program; release a child only when no task waits on it.
fn release_child(child: Child&) {
    let i = detail_proc_check(child);
    detail_proc_release(i);
    child.process = 0;
    child.stdin = Pipe {};
    child.stdout = Pipe {};
    child.stderr = Pipe {};
}

fn detail_proc_release(i: i64) {
    if !detail_procs[i].done {
        // Killed, and reaped now if it has already ended; otherwise the backend reaps it from the runtime's loop. A
        // release never waits.
        detail_proc_signal(i, 9);
        if !detail_procs[i].sim { detail_proc_poll(i); }
    }
    let p = detail_procs[i];
    for h in p.pipes { if detail_source_live(h) { detail_pipe_close_any(h); } }
    if detail_source_live(p.watch) {
        let w = detail_source_check(p.watch);
        detail_source_update(w, detail_FAILED, 0);
        detail_source_release(w);
    }
    if p.sim {
        detail_sim_child_release(p.sys);
    } else {
        aukio_sys::proc_release(p.sys, p.done);
    }
    detail_proc_free_record(i);
}

// Reaps children that were killed by a release but had not ended yet; the backend keeps them.
fn detail_proc_reap_orphans() {
    if detail_real && detail_os_started { aukio_sys::reap_orphans(); }
}

// Kills every child that is still running and reaps it, and closes the parent's ends of every child's pipes; the
// records stay, so `try_wait` still reports how each child ended. `aukio::shutdown` calls it after the tasks are gone.
fn detail_proc_stop_all() {
    var i = 0;
    while i < detail_procs.len {
        if detail_procs[i].used {
            if !detail_procs[i].done {
                detail_proc_signal(i, 9);
                if !detail_procs[i].sim {
                    var tries = 0;
                    while tries < 50 {
                        let e = detail_proc_poll(i);
                        if e.err != Err.Again { break; }
                        sleep_ms(1);
                        tries += 1;
                    }
                }
            }
            let p = detail_procs[i];
            for h in p.pipes { if detail_source_live(h) { detail_pipe_close_any(h); } }
        }
        i += 1;
    }
    detail_proc_reap_orphans();
}

// Starts a new world: every child is stopped as by `shutdown`, and the backend forgets them.
fn detail_proc_reset() {
    detail_proc_stop_all();
    var i = 0;
    while i < detail_procs.len {
        if detail_procs[i].used && !detail_procs[i].sim { aukio_sys::proc_release(detail_procs[i].sys, detail_procs[i].done); }
        i += 1;
    }
    detail_procs.clear();
    detail_proc_free = -1;
    detail_proc_count = 0;
}

// Forgets every command, child record, read-ahead and script: a new world (`aukio_testing::use_sim` and `use_os`),
// after `detail_proc_reset` stopped the children of the old one.
fn detail_children_reset() {
    detail_cmd_reset();
    detail_ra_reset();
    detail_arena_reset();
    detail_sim_proc_reset();
    detail_procs.clear();
    detail_proc_free = -1;
    detail_proc_count = 0;
}
