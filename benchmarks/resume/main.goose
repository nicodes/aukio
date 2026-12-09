// main.goose: what one resume costs against the size of the task's frame and the depth of its combinators. Each kind
// runs on the simulated operating system (no system calls, a virtual clock) and is timed on the machine's own clock,
// twice: with 1000 tasks alive at once, whose frames together may not fit in the caches, and with 8, which do. The
// difference is the memory system's share; what remains is the cost of the switch itself. Build in release mode with
// `goose build benchmarks/resume/main.goose` and run the program with `report` to print the table, or with `check` for a
// quick smoke run.
import aukio from "../..";
import platform.aukio;
import os;
import tasks;

fn spawn_kind(kind: i64) {
    if kind == 0 { aukio::spawn_detached(tasks, spin_a {}); }
    else if kind == 1 { aukio::spawn_detached(tasks, spin_b {}); }
    else if kind == 2 { aukio::spawn_detached(tasks, spin_c {}); }
    else if kind == 3 { aukio::spawn_detached(tasks, spin_d {}); }
    else if kind == 4 { aukio::spawn_detached(tasks, spin_e {}); }
    else if kind == 5 { aukio::spawn_detached(tasks, nest_1 {}); }
    else if kind == 6 { aukio::spawn_detached(tasks, nest_2 {}); }
    else { aukio::spawn_detached(tasks, nest_3 {}); }
}

// Nanoseconds per resume with `copies` tasks alive together, over about `target` resumes in all.
fn measure(kind: i64, copies: i64, target: i64) -> i64 {
    // A task is resumed once per spin and once to finish.
    let per_task = SPINS + 1;
    let rounds = max(1, target / (copies * per_task));
    var took: i64 = 0;
    for r in rounds {
        aukio_testing::use_sim(1);
        for i in copies { spawn_kind(kind); }
        let started = clock_ns();
        aukio::run(tasks);
        took += clock_ns() - started;
        assert(aukio_testing::live() == 0);
        aukio_testing::reset(tasks, 1);
    }
    return took / (rounds * copies * per_task);
}

fn row(kind: i64, label: const u8[:], target: i64, report: bool) {
    // The quick check only proves that every kind runs; the real run uses 1000 tasks.
    let crowded = measure(kind, if report { 1000 } else { 20 }, target);
    let resident = measure(kind, 8, target);
    if report { print(label, ": ", resident, " ns per resume with 8 tasks alive, ", crowded, " ns with 1000"); }
}

fn main() {
    let values = args();
    let report = values.len > 1 && values[1] == "report";
    assert(report || (values.len > 1 && values[1] == "check"));
    let target = if report { 2000000 } else { 2000 };
    row(0, "spinner, 16-byte ballast", target, report);
    row(1, "spinner, 128-byte ballast", target, report);
    row(2, "spinner, 1 KiB ballast", target, report);
    row(3, "spinner, 4 KiB ballast", target, report);
    row(4, "spinner, 16 KiB ballast", target, report);
    row(5, "one combinator (timeout)", target, report);
    row(6, "two nested (timeout, select2)", target, report);
    row(7, "three nested (timeout, select2, timeout)", target, report);
    print("resume benchmark ", if report { "reported" } else { "checked" });
}
