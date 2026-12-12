// tasks.goose: drive a line-oriented child program (engine.goose, run by `goose run`) over its stdin and stdout.
var line:       u8[1024] = [0; 1024];                 // a coroutine cannot lend its own locals: buffers are globals
var goose_path: u8[1024] = [0; 1024];

fn request(k: i64) -> const u8[:] {
    if k == 0 { return "1 2 3\n"; }
    if k == 1 { return "40 2\n"; }
    return "-7 7\n";
}

coro fn supervise() yield aukio::Waits resume aukio::Event {
    let found = aukio::find_program("goose", goose_path);   // a PATH lookup, without running anything
    guard found.err == aukio::Err.Ok else { print("goose is not on the PATH"); return; }
    let cmd = aukio::command(goose_path[..found.n]);
    aukio::arg(cmd, "run");
    aukio::arg(cmd, "examples/supervisor/engine.goose");
    aukio::set_stdin(cmd, aukio::Stdio.Pipe);                 // stdio is Null unless asked for
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    var c = cmd;
    let started = aukio::spawn_process(c);
    guard started.err == aukio::Err.Ok else { print("could not start the engine: ", started.err); return; }
    var child = started.child;
    for k in 3 {
        aukio::write_pipe_all(child.stdin, request(k));       // waits while the pipe is full
        let r = aukio::read_line(child.stdout, line);         // one line, at most line.len bytes
        guard r.err == aukio::Err.Ok && r.delimited else { print("the engine stopped answering"); break; }
        print("sum of ", request(k)[..request(k).len - 1], " is ", line[..r.n]);
    }
    aukio::close_pipe(child.stdin);                           // end of input: the engine exits
    let t = aukio::timeout(5000, aukio::wait_child { child });
    if t.finished {
        print("engine exited with code ", result(t.child).code);
    } else {
        let e = aukio::stop_child(child, 1000);               // terminate, wait up to 1 s, then kill
        print("engine stopped by signal ", e.signal);
    }
    aukio::release_child(child);                              // frees the record, closes pipes still open
}

root struct Tasks { supervisors: aukio::Cell<supervise>[>..] = [] }
var tasks: Tasks = Tasks { .. };
