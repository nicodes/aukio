// Real child processes on every system: a Python child (tests/process/child.py) driven through pipes. Round trips,
// large output read slowly, large input written with backpressure, stderr apart from stdout, a child that exits while
// the parent reads, exit codes and signals, a child that ignores terminate, grandchildren, a missing program, many
// children at once, a child that outlives a cancelled task, extra pipes on descriptors 3 and 4 with a multi-megabyte
// message, environment and directory, terminal safety and shutdown. The same program runs on both Goose backends.
//
//     goose run tests/process/main.goose -- <python> <path of child.py>
import aukio from "../..";
import platform.aukio;
import os;

var python: u8[>..] = [];
var script: u8[>..] = [];

// Buffers live in globals: a coroutine cannot lend its own locals to the coroutines it calls.
var line_bufs: u8[65536]    = [0; 65536];
var big_in:    u8[65536]    = [0; 65536];
var payload:   u8[8388608]  = [0; 8388608];
var message:   u8[4194304]  = [0; 4194304];
var ticks:     i64          = 0;
var many_ok:   i64          = 0;
var kept:      aukio::Child = aukio::Child {};

fn line_buf(id: i64) -> u8[:] { return line_bufs[id * 1024..(id + 1) * 1024]; }

// A command running the child script in `mode`.
fn child_cmd(mode: const u8[:]) -> aukio::Command {
    let cmd = aukio::command(python);
    aukio::arg(cmd, "-u");
    aukio::arg(cmd, script);
    aukio::arg(cmd, mode);
    return cmd;
}

fn start(cmd: aukio::Command) -> aukio::Child {
    var c = cmd;
    let s = aukio::spawn_process(c);
    if s.err != aukio::Err.Ok { print("spawn failed: ", s.err); assert(false); }
    return s.child;
}

fn text(n: i64) -> const u8[:] { return line_buf(0)[..n]; }

// Growable text cannot be held across a yield (coroutines.md R1), so the coroutines below build their messages with
// these ordinary functions, into the scratch buffer `out`, and get the length back.
var scratch: u8[65536] = [0; 65536];
fn scratch_buf(id: i64) -> u8[:] { return scratch[id * 1024..(id + 1) * 1024]; }

fn say(id: i64, a: const u8[:], n: i64, b: const u8[:]) -> const u8[:] {
    var s: u8[>..] = [];
    format(s, a, n, b);
    let out = scratch_buf(id);
    for k in s.len { out[k] = s[k]; }
    return out[..s.len];
}

fn same(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for k in a.len { if a[k] != b[k] { return false; } }
    return true;
}

// A command running the child script in `mode` with one number argument.
fn child_cmd_n(mode: const u8[:], n: i64) -> aukio::Command {
    let cmd = child_cmd(mode);
    var s: u8[>..] = [];
    format(s, n);
    aukio::arg(cmd, s);
    return cmd;
}

fn pattern(position: i64) -> u8 { return ((position * 7 + (position >> 10)) & 255) as! u8; }

fn system() -> const u8[:] { return aukio_sys::os(); }

coro fn ticker() yield aukio::Waits resume aukio::Event {
    loop {
        let e = aukio::sleep(1);
        if e != aukio::Err.Ok { return; }
        ticks += 1;
    }
}

// ---- the phases ----

coro fn echo_round_trip() yield aukio::Waits resume aukio::Event {
    let cmd = child_cmd("echo");
    aukio::set_stdin(cmd, aukio::Stdio.Pipe);
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    var child = start(cmd);
    for k in 3 {
        let w = aukio::write_pipe_all(child.stdin, say(0, "line ", k, "\n"));
        guard w.err == aukio::Err.Ok else { print("write failed"); return; }
        let r = aukio::read_line(child.stdout, line_buf(0));
        print("echo: ", r.err, " ", r.delimited, " '", text(r.n), "'");
    }
    aukio::close_pipe(child.stdin);
    let end = aukio::read_line(child.stdout, line_buf(0));
    print("echo end: ", end.err, " ", end.n, " ", end.delimited);
    let e = aukio::wait_child(child);
    print("echo exit: ", e.err, " ", e.code, " ", e.signal);
    aukio::release_child(child);
}

coro fn big_output() yield aukio::Waits resume aukio::Event {
    let total = 4000000;
    let cmd = child_cmd_n("big", total);
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    var child = start(cmd);
    let before = ticks;
    var got = 0;
    var good = true;
    var reads = 0;
    loop {
        let r = aukio::read_pipe(child.stdout, big_in[..4096]);
        guard r.err == aukio::Err.Ok else { print("big read failed: ", r.err); break; }
        if r.n == 0 { break; }
        for k in r.n { if big_in[k] != pattern(got + k) { good = false; } }
        got += r.n;
        reads += 1;
        // A slow reader: the child fills the pipe and waits for us.
        if reads % 64 == 0 { aukio::sleep(1); }
    }
    let e = aukio::wait_child(child);
    print("big output: ", got == total, " ", good, " exit ", e.code, ", other tasks ran: ", ticks > before);
    aukio::release_child(child);
}

coro fn big_input() yield aukio::Waits resume aukio::Event {
    let total = 8000000;
    var sum: i64 = 0;
    for k in total {
        payload[k] = ((k * 13 + (k >> 8)) & 255) as! u8;
        sum += payload[k];
    }
    let cmd = child_cmd("sink");
    aukio::set_stdin(cmd, aukio::Stdio.Pipe);
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    var child = start(cmd);
    let before = ticks;
    let w = aukio::write_pipe_all(child.stdin, payload[..total]);
    aukio::close_pipe(child.stdin);
    let r = aukio::read_line(child.stdout, line_buf(0));
    let agrees = same(line_buf(0)[..r.n], say(1, "got 8000000 ", sum % 1000000007, ""));
    let e = aukio::wait_child(child);
    print("big input: ", w.err, " ", w.n == total, " child agrees: ", agrees, " exit ", e.code, ", other tasks ran: ", ticks > before);
    aukio::release_child(child);
}

coro fn separate_streams() yield aukio::Waits resume aukio::Event {
    let cmd = child_cmd("streams");
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    aukio::set_stderr(cmd, aukio::Stdio.Pipe);
    var child = start(cmd);
    let a = aukio::read_line(child.stdout, line_buf(0));
    print("stdout: '", line_buf(0)[..a.n], "'");
    let b = aukio::read_line(child.stderr, line_buf(1));
    print("stderr: '", line_buf(1)[..b.n], "'");
    let e = aukio::wait_child(child);
    print("streams exit: ", e.code);
    aukio::release_child(child);
}

coro fn exits_mid_read() yield aukio::Waits resume aukio::Event {
    let cmd = child_cmd("partial");
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    var child = start(cmd);
    let a = aukio::read_line(child.stdout, line_buf(0));
    print("partial: ", a.err, " '", text(a.n), "' delimited ", a.delimited);
    let b = aukio::read_line(child.stdout, line_buf(0));
    print("then: ", b.err, " ", b.n);
    let e = aukio::wait_child(child);
    print("partial exit: ", e.code);
    aukio::release_child(child);
}

coro fn exit_codes() yield aukio::Waits resume aukio::Event {
    for code in 3 {
        var child = start(child_cmd_n("exit", code * 7));
        let e = aukio::wait_child(child);
        print("exit ", code * 7, ": ", e.err, " ", e.code, " ", e.signal);
        let again = aukio::try_wait(child);
        print("try_wait again: ", again.code == e.code);
        aukio::release_child(child);
    }
}

// Waits for the child's "ready" line, so a signal does not arrive before the child set itself up.
coro fn ready(child: aukio::Child) -> bool yield aukio::Waits resume aukio::Event {
    let r = aukio::read_line(child.stdout, line_buf(2));
    return r.err == aukio::Err.Ok && r.n == 5;
}

coro fn signals() yield aukio::Waits resume aukio::Event {
    {
        let cmd = child_cmd("sleep");
        aukio::set_stdout(cmd, aukio::Stdio.Pipe);
        var child = start(cmd);
        let up = ready(child);
        print("sleeping child ready: ", up);
        print("try_wait while running: ", aukio::try_wait(child).err);
        aukio::kill_child(child);
        let e = aukio::wait_child(child);
        print("killed: ", e.err, " ", e.code, " ", e.signal);
        aukio::release_child(child);
    }
    {
        let cmd = child_cmd("sleep");
        aukio::set_stdout(cmd, aukio::Stdio.Pipe);
        var child = start(cmd);
        ready(child);
        aukio::terminate_child(child);
        let e = aukio::wait_child(child);
        print("terminated: ", e.err, " ", e.code, " ", e.signal);
        aukio::release_child(child);
    }
    {
        let cmd = child_cmd("ignore");
        aukio::set_stdout(cmd, aukio::Stdio.Pipe);
        var child = start(cmd);
        ready(child);
        let t0 = aukio::now();
        let e = aukio::stop_child(child, 300);
        let waited = aukio::now() - t0;
        // Windows has no terminate request: the stop ends the job at once.
        let want = if system() == "windows" { 15 } else { 9 };
        print("stopped a child that ignores terminate: ", e.err, " ", e.signal == want, " after the grace: ",
              system() == "windows" || waited >= 300000000);
        aukio::release_child(child);
    }
}

// Starts the child script in `mode`, reads the grandchild's process id it prints, and returns it.
coro fn grandchild_pid(child: aukio::Child) -> i64 yield aukio::Waits resume aukio::Event {
    let r = aukio::read_line(child.stdout, line_buf(3));
    var pid: i64 = 0;
    for k in r.n { pid = pid * 10 + (line_buf(3)[k] - '0'); }
    return pid;
}

coro fn check_gone(pid: i64) -> bool yield aukio::Waits resume aukio::Event {
    let cmd = child_cmd_n("alive", pid);
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    var child = start(cmd);
    let r = aukio::read_line(child.stdout, line_buf(4));
    aukio::wait_child(child);
    aukio::release_child(child);
    return r.n == 4 && line_buf(4)[0] == 'd';
}

coro fn grandchildren() yield aukio::Waits resume aukio::Event {
    {
        let cmd = child_cmd("grandchild");
        aukio::set_stdout(cmd, aukio::Stdio.Pipe);
        var child = start(cmd);
        let pid = grandchild_pid(child);
        aukio::kill_child(child);
        aukio::wait_child(child);
        let gone = check_gone(pid);
        print("grandchild gone after the child was killed: ", gone);
        aukio::release_child(child);
    }
    {
        let cmd = child_cmd("orphaner");
        aukio::set_stdout(cmd, aukio::Stdio.Pipe);
        var child = start(cmd);
        let pid = grandchild_pid(child);
        let e = aukio::wait_child(child);
        let gone = check_gone(pid);
        print("orphaner exit ", e.code, ", grandchild gone after the child exited: ", gone);
        aukio::release_child(child);
    }
}

fn missing() {
    var path: u8[1024] = [0; 1024];
    let f = aukio::find_program("aukio-no-such-program-anywhere", path);
    print("find a missing program: ", f.err);
    var cmd = aukio::command("aukio-no-such-program-anywhere");
    let s = aukio::spawn_process(cmd);
    print("spawn a missing program: ", s.err);
    var cmd2 = aukio::command("./aukio/no/such/dir/program");
    let s2 = aukio::spawn_process(cmd2);
    print("spawn a missing path: ", s2.err);
    let g = aukio::find_program(python, path);
    var same = g.n == python.len;
    if same { for k in g.n { if path[k] != python[k] { same = false; } } }
    print("find the interpreter by its path: ", g.err, " ", same);
    var bad = aukio::command(python);
    aukio::arg(bad, "a\0b");
    print("an argument with a NUL byte: ", aukio::spawn_process(bad).err);
}

// The interpreter found by its bare name through the PATH the command sets.
coro fn by_name() yield aukio::Waits resume aukio::Event {
    var slash = -1;
    for k in python.len { if python[k] == '/' || python[k] == '\\' { slash = k; } }
    let cmd = aukio::command(python[slash + 1..]);
    aukio::set_env(cmd, "PATH", python[..slash]);
    aukio::arg(cmd, script);
    aukio::arg(cmd, "exit");
    aukio::arg(cmd, "5");
    var c = cmd;
    let s = aukio::spawn_process(c);
    print("spawn by name on the command's PATH: ", s.err);
    if s.err == aukio::Err.Ok {
        var child = s.child;
        let e = aukio::wait_child(child);
        print("by name exit: ", e.code);
        aukio::release_child(child);
    }
}

coro fn one_of_many(id: i64) yield aukio::Waits resume aukio::Event {
    let cmd = child_cmd("echo");
    aukio::set_stdin(cmd, aukio::Stdio.Pipe);
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    var child = start(cmd);
    aukio::write_pipe_all(child.stdin, say(8 + id, "child ", id, "\n"));
    aukio::close_pipe(child.stdin);
    let r = aukio::read_line(child.stdout, line_buf(8 + id));
    let good = same(line_buf(8 + id)[..r.n], say(8 + id, "echo: child ", id, ""));
    let e = aukio::wait_child(child);
    if good && e.code == 0 { many_ok += 1; }
    aukio::release_child(child);
}

coro fn many() yield aukio::Waits resume aukio::Event {
    var handles: aukio::Handle<one_of_many>[..24] = [];
    for id in 24 { handles.push(aukio::spawn(tasks, one_of_many { id })); }
    for h in handles {
        aukio::join(tasks, h);
        aukio::detach(tasks, h);
    }
    print("many children at once: ", many_ok, " of 24");
}

coro fn supervisor_that_is_cancelled() yield aukio::Waits resume aukio::Event {
    let cmd = child_cmd("sleep");
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    kept = start(cmd);
    let r = aukio::read_line(kept.stdout, line_buf(5));
    // Waits for ever: the child writes nothing more.
    let again = aukio::read_line(kept.stdout, line_buf(5));
    print("supervisor stopped: ", again.err);
}

coro fn outlives() yield aukio::Waits resume aukio::Event {
    let h = aukio::spawn(tasks, supervisor_that_is_cancelled {});
    aukio::sleep(1500);
    aukio::cancel(tasks, h, 0);
    aukio::join(tasks, h);
    aukio::detach(tasks, h);
    print("child still runs after its task was cancelled: ", aukio::try_wait(kept).err);
    let e = aukio::stop_child(kept, 1000);
    print("then stopped: ", e.err, " ", e.signal != 0);
    aukio::release_child(kept);
}

coro fn extra_pipes() yield aukio::Waits resume aukio::Event {
    let cmd = child_cmd("pipes");
    let to = aukio::extra_pipe(cmd, 3, aukio::Flow.ToChild);
    let from = aukio::extra_pipe(cmd, 4, aukio::Flow.FromChild);
    print("extra pipes: ", to.err, " ", from.err);
    aukio::arg(cmd, say(0, "", to.number, ""));
    aukio::arg(cmd, say(1, "", from.number, ""));
    var child = start(cmd);
    var w = to.pipe;
    var r = from.pipe;
    // Small messages, then one of three megabytes.
    for k in 3 {
        let m = say(2, "{\"id\":", k, "}\0");
        aukio::write_pipe_all(w, m);
        let got = aukio::read_until(r, 0, message);
        print("message ", k, ": ", got.err, " ", got.delimited, " '", message[..got.n], "'");
    }
    let size = 3 * 1048576;
    for k in size { message[k] = ('a' + (k % 26)) as! u8; }
    message[size] = 0;
    let sent = aukio::write_pipe_all(w, message[..size + 1]);
    for k in size + 1 { message[k] = 0; }
    let got = aukio::read_until(r, 0, message);
    var good = got.n == size;
    for k in size { if message[k] != ('a' + (k % 26)) as! u8 { good = false; } }
    print("three megabytes through descriptor 3 and back on 4: ", sent.err, " ", got.err, " ", got.delimited, " ", good);
    // A buffer shorter than the message gets it in parts.
    aukio::write_pipe_all(w, "0123456789\0");
    let p1 = aukio::read_until(r, 0, message[..4]);
    let p2 = aukio::read_until(r, 0, message[4..8]);
    let p3 = aukio::read_until(r, 0, message[8..12]);
    print("in parts: ", p1.err, " ", p1.n, " ", p2.err, " ", p2.n, " ", p3.err, " ", p3.n, " ", p3.delimited, " '", message[..10], "'");
    aukio::close_pipe(w);
    let end = aukio::read_until(r, 0, message);
    print("extra pipe end: ", end.err, " ", end.n);
    let e = aukio::wait_child(child);
    print("pipes exit: ", e.code);
    // Releasing the child closes its pipes still open, the extra ones included.
    aukio::release_child(child);
}

// The same pipes found by their descriptor numbers in the child (on Windows, its C runtime's descriptors 3 and 4).
coro fn extra_pipes_by_descriptor() yield aukio::Waits resume aukio::Event {
    let cmd = child_cmd("pipes");
    let to = aukio::extra_pipe(cmd, 3, aukio::Flow.ToChild);
    let from = aukio::extra_pipe(cmd, 4, aukio::Flow.FromChild);
    aukio::arg(cmd, "3");
    aukio::arg(cmd, "4");
    var child = start(cmd);
    var w = to.pipe;
    var r = from.pipe;
    aukio::write_pipe_all(w, "by descriptor\0");
    let got = aukio::read_until(r, 0, message);
    print("descriptors 3 and 4: ", got.err, " '", message[..got.n], "'");
    aukio::close_pipe(w);
    let e = aukio::wait_child(child);
    print("descriptors exit: ", e.code);
    // Releasing the child closes its pipes still open, the extra ones included.
    aukio::release_child(child);
}

coro fn environment() yield aukio::Waits resume aukio::Event {
    let cmd = aukio::command(python);
    aukio::arg(cmd, script);
    aukio::arg(cmd, "env");
    aukio::arg(cmd, "two words");
    aukio::arg(cmd, "quote\"d");
    aukio::arg(cmd, "");
    aukio::arg(cmd, "back\\slash\\");
    aukio::set_env(cmd, "AUKIO_TEST_VALUE", "set by aukio");
    aukio::set_env(cmd, "AUKIO_TEST_GONE", "x");
    aukio::remove_env(cmd, "AUKIO_TEST_GONE");
    aukio::current_dir(cmd, "tests");
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    var child = start(cmd);
    let r = aukio::read_line(child.stdout, line_buf(6));
    print("environment: ", line_buf(6)[..r.n]);
    aukio::wait_child(child);
    aukio::release_child(child);
}

coro fn terminal_safety() yield aukio::Waits resume aukio::Event {
    let cmd = child_cmd("tty");
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    var child = start(cmd);
    let r = aukio::read_line(child.stdout, line_buf(7));
    print(line_buf(7)[..r.n]);
    aukio::wait_child(child);
    aukio::release_child(child);
}

coro fn run_all() yield aukio::Waits resume aukio::Event {
    let t = aukio::spawn(tasks, ticker {});
    echo_round_trip();
    big_output();
    big_input();
    separate_streams();
    exits_mid_read();
    exit_codes();
    signals();
    grandchildren();
    missing();
    by_name();
    many();
    outlives();
    extra_pipes();
    extra_pipes_by_descriptor();
    environment();
    terminal_safety();
    aukio::cancel(tasks, t, 0);
    aukio::join(tasks, t);
    aukio::detach(tasks, t);
}

coro fn left_running() yield aukio::Waits resume aukio::Event {
    let cmd = child_cmd("sleep");
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    kept = start(cmd);
    aukio::read_line(kept.stdout, line_buf(5));
    aukio::sleep(100000);
}

root struct Tasks {
    runs:          aukio::Cell<run_all>[>..]                      = [],
    tickers:       aukio::Cell<ticker>[>..]                       = [],
    many_children: aukio::Cell<one_of_many>[>..]                  = [],
    supervisors:   aukio::Cell<supervisor_that_is_cancelled>[>..] = [],
    left:          aukio::Cell<left_running>[>..]                 = [],
}
var tasks: Tasks = Tasks { .. };

fn main() {
    let values = args();
    assert(values.len == 3);
    python.append(values[1]);
    script.append(values[2]);
    aukio::spawn_detached(tasks, run_all {});
    aukio::run(tasks);
    print("held after the run: ", aukio_testing::held());
    // Shutdown kills a child that is still running and reaps it.
    aukio::spawn_detached(tasks, left_running {});
    aukio::wait_until(tasks, aukio::now() + 3000000000);
    aukio::shutdown(tasks, 100);
    let e = aukio::try_wait(kept);
    print("after shutdown: ", e.err, " ", e.signal == 9);
    aukio::release_child(kept);
    print("held at the end: ", aukio_testing::held());
}
