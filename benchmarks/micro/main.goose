// main.goose: runtime microbenchmarks on the real backend, each the same program shape as benchmarks/reference/src/bin/micro.rs
// (Tokio current-thread). One benchmark per process:
//     goose build benchmarks/micro/main.goose -o aukio-micro && ./aukio-micro spawn 200000   (timers takes the deadline spread in ms as a third argument)
// Benchmarks: spawn (spawn then join, in batches of 1000), spawn_seq (spawn, join, repeat), timers (arm N sleepers on one
// deadline window, then let them all fire), channel (producer to consumer through a bounded channel), pingpong (two tasks
// waking each other through Notify), idle (N sleeping tasks, then report so the harness can read the resident memory).
// Each prints one line: the benchmark's name, N and the cost in nanoseconds per operation.
import aukio from "../..";
import platform.aukio;
import os;
import tasks;

fn parse(s: const u8[:]) -> i64 {
    var p: i64 = 0;
    for i in s.len { p = p * 10 + (s[i] - '0') as i64; }
    return p;
}

fn main() {
    let values = args();
    assert(values.len > 2);
    let name = values[1];
    n_total = parse(values[2]);
    if values.len > 3 { spread_ms = parse(values[3]); }
    if values.len > 4 { aukio::set_timer_slack(parse(values[4])); }
    if name == "spawn" { aukio::spawn_detached(tasks, bench_spawn {}); }
    else if name == "spawn_seq" { aukio::spawn_detached(tasks, bench_spawn_seq {}); }
    else if name == "timers" { aukio::spawn_detached(tasks, bench_timers {}); }
    else if name == "channel" { aukio::spawn_detached(tasks, bench_channel {}); }
    else if name == "pingpong" { aukio::spawn_detached(tasks, bench_pingpong {}); }
    else if name == "idle" { aukio::spawn_detached(tasks, bench_idle {}); }
    else { print("unknown benchmark"); return; }
    aukio::run(tasks);
}
