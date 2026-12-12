// Child processes under the simulation backend: scripted children on the virtual clock, through the same API as real
// ones. Output at given times, recorded input, exits, terminate and kill, extra pipes, messages split across reads,
// a read that times out mid-message and loses nothing, a child blocked on a full pipe, and no leaks.
import aukio from "../..";
import platform.aukio;

var buf:  u8[4096] = [0; 4096];
var buf2: u8[4096] = [0; 4096];

fn engine_script() -> aukio_testing::Script {
    let s = aukio_testing::script("engine");
    aukio_testing::script_output(s, 10, 1, "ready\n");
    aukio_testing::script_output(s, 25, 2, "warming up\n");
    aukio_testing::script_output(s, 40, 1, "tick 1\ntick");
    aukio_testing::script_output(s, 90, 1, " 2\n");
    aukio_testing::script_exit_on_eof(s, 0);
    return s;
}

var engine: aukio_testing::Script = aukio_testing::Script {};

coro fn supervise() yield aukio::Waits resume aukio::Event {
    let cmd = aukio::command("engine");
    aukio::arg(cmd, "--fast");
    aukio::arg(cmd, "two words");
    aukio::set_stdin(cmd, aukio::Stdio.Pipe);
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    aukio::set_stderr(cmd, aukio::Stdio.Pipe);
    var c = cmd;
    let s = aukio::spawn_process(c);
    print("spawn: ", s.err, " pid ", aukio::child_id(s.child));
    var child = s.child;
    loop {
        let r = aukio::read_line(child.stdout, buf);
        if r.err != aukio::Err.Ok || r.n == 0 { break; }
        print(aukio::now() / 1000000, " ms stdout '", buf[..r.n], "'");
        if r.n == 5 {
            aukio::write_pipe_all(child.stdin, "go\n");
            let e = aukio::read_line(child.stderr, buf2);
            print(aukio::now() / 1000000, " ms stderr '", buf2[..e.n], "'");
        }
        if r.n == 6 && buf[5] == '2' { aukio::close_pipe(child.stdin); }
    }
    let e = aukio::wait_child(child);
    print(aukio::now() / 1000000, " ms exit ", e.err, " ", e.code, " ", e.signal);
    let got = aukio_testing::script_input(engine, 0);
    print("input recorded: '", got[..got.len - 1], "' and a line feed, closed ", aukio_testing::script_input_closed(engine, 0));
    print("args: ", aukio_testing::script_args(engine).len, " bytes, ended ", aukio_testing::script_ended(engine));
    aukio::release_child(child);
}

coro fn stopping() yield aukio::Waits resume aukio::Event {
    let stubborn = aukio_testing::script("stubborn");
    aukio_testing::script_ignore_terminate(stubborn);
    var c1 = aukio::command("stubborn");
    var a = aukio::spawn_process(c1).child;
    let t0 = aukio::now();
    let e = aukio::stop_child(a, 500);
    print("stop a child that ignores terminate: ", e.code, " ", e.signal, " after ", (aukio::now() - t0) / 1000000, " ms");
    aukio::release_child(a);

    let polite = aukio_testing::script("polite");
    var c2 = aukio::command("polite");
    var b = aukio::spawn_process(c2).child;
    print("running: ", aukio::try_wait(b).err);
    let t1 = aukio::now();
    let f = aukio::stop_child(b, 500);
    print("stop a polite child: ", f.signal, " after ", (aukio::now() - t1) / 1000000, " ms");
    aukio::release_child(b);

    let quitter = aukio_testing::script("quitter");
    aukio_testing::script_exit(quitter, 30, 4);
    var c3 = aukio::command("quitter");
    var q = aukio::spawn_process(c3).child;
    let g = aukio::wait_child(q);
    print("exit by itself at ", aukio::now() / 1000000, " ms: ", g.code, " ", g.signal);
    aukio::kill_child(q);
    print("kill after exit changes nothing: ", aukio::try_wait(q).code);
    aukio::release_child(q);
}

coro fn messages() yield aukio::Waits resume aukio::Event {
    let s = aukio_testing::script("bridge");
    aukio_testing::script_output(s, 5, 4, "{\"a\":1}\0{\"b\"");
    aukio_testing::script_output(s, 200, 4, ":2}\0tail");
    aukio_testing::script_exit(s, 300, 0);
    let cmd = aukio::command("bridge");
    let to = aukio::extra_pipe(cmd, 3, aukio::Flow.ToChild);
    let from = aukio::extra_pipe(cmd, 4, aukio::Flow.FromChild);
    print("extra pipes: ", to.err, " ", to.number, " ", from.err, " ", from.number);
    var c = cmd;
    var child = aukio::spawn_process(c).child;
    var w = to.pipe;
    let r = from.pipe;
    aukio::write_pipe_all(w, "{\"cmd\":1}\0");
    let m1 = aukio::read_until(r, 0, buf);
    print(aukio::now() / 1000000, " ms message '", buf[..m1.n], "' ", m1.delimited);
    // The second message is half there: a read with a deadline gives up and loses nothing.
    let t = aukio::timeout(50, aukio::read_until { r, 0, buf });
    print("timed out: ", !t.finished);
    let m2 = aukio::read_until(r, 0, buf);
    print(aukio::now() / 1000000, " ms message '", buf[..m2.n], "' ", m2.delimited);
    let m3 = aukio::read_until(r, 0, buf[..2]);
    print("too long: ", m3.err, " '", buf[..m3.n], "'");
    let m4 = aukio::read_until(r, 0, buf);
    print("last: ", m4.err, " '", buf[..m4.n], "' ", m4.delimited);
    let m5 = aukio::read_until(r, 0, buf);
    print("end: ", m5.err, " ", m5.n);
    let sent = aukio_testing::script_input(s, 3);
    print("sent: ", sent.len, " bytes, ending in NUL: ", sent[sent.len - 1] == 0);
    aukio::wait_child(child);
    aukio::release_child(child);
}

var big: u8[65536] = [0; 65536];

// A scripted child blocked writing to a full pipe reads no input and cannot exit, as a real one: a parent that writes
// everything before it reads waits forever (here, until its deadline), and the child exits only once its output is read.
coro fn backpressure() yield aukio::Waits resume aukio::Event {
    let s = aukio_testing::script("filter");
    for k in 4 { aukio_testing::script_output(s, 5, 1, big[..16384]); }
    aukio_testing::script_exit(s, 10, 3);
    var c = aukio::command("filter");
    aukio::set_stdin(c, aukio::Stdio.Pipe);
    aukio::set_stdout(c, aukio::Stdio.Pipe);
    var child = aukio::spawn_process(c).child;
    let start = aukio::now();
    // By 20 ms the child has filled its output pipe and is blocked on it.
    aukio::sleep(20);
    let t = aukio::timeout(100, aukio::write_pipe_all { child.stdin, big });
    print("writing everything before reading: finished ", t.finished, " after ", (aukio::now() - start) / 1000000, " ms");
    print("still running though its exit was due: ", aukio::try_wait(child).err);
    var total = 0;
    loop {
        let r = aukio::read_pipe(child.stdout, buf);
        if r.err != aukio::Err.Ok || r.n == 0 { break; }
        total += r.n;
    }
    let e = aukio::wait_child(child);
    print("read ", total, " bytes, then it exited: ", e.err, " ", e.code);
    aukio::release_child(child);
}

fn missing() {
    var path: u8[64] = [0; 64];
    let f = aukio::find_program("engine", path);
    print("find engine: ", f.err, " '", path[..f.n], "'");
    print("find nothing: ", aukio::find_program("nothing", path).err);
    var c = aukio::command("nothing");
    print("spawn nothing: ", aukio::spawn_process(c).err);
    var d = aukio::command("engine");
    aukio::set_env(d, "", "x");
    print("empty environment name: ", aukio::spawn_process(d).err);
    var e = aukio::command("engine");
    let p = aukio::extra_pipe(e, 2, aukio::Flow.ToChild);
    print("extra pipe on 2: ", p.err);
    aukio::discard_command(e);
}

root struct Tasks {
    sup:  aukio::Cell<supervise>[>..]    = [],
    stop: aukio::Cell<stopping>[>..]     = [],
    msg:  aukio::Cell<messages>[>..]     = [],
    back: aukio::Cell<backpressure>[>..] = [],
}
var tasks: Tasks = Tasks { .. };

fn main() {
    for round in 2 {
        aukio_testing::reset(tasks, 7);
        engine = engine_script();
        missing();
        aukio::spawn_detached(tasks, supervise {});
        aukio::run(tasks);
        aukio_testing::check_invariants();
        aukio::spawn_detached(tasks, stopping {});
        aukio::run(tasks);
        aukio::spawn_detached(tasks, messages {});
        aukio::run(tasks);
        aukio::spawn_detached(tasks, backpressure {});
        aukio::run(tasks);
        aukio_testing::check_invariants();
        print("held: ", aukio_testing::held());
    }
}
