namespace aukio_testing;
import src.types.types;
import src.core.state;
import src.io.arena;
import src.sim.process;

// Scripted child processes for the simulation backend: what `aukio::spawn_process` starts while `use_sim` is in force.
// A script plays a child on the virtual clock: output at given times on given descriptors, an exit, and an answer to
// a terminate request; and it records what the parent sends it. Register scripts after `use_sim` and before the spawn.

// A registered script, for the functions below.
struct Script { id: i64 = -1 }

fn detail_script_check(s: Script) -> i64 {
    aukio::detail_require(s.id >= 0 && s.id < aukio::detail_scripts.len, "aukio_testing: an unknown script was used");
    return s.id;
}

// Registers a script for `program`: the next `aukio::spawn_process` of a command for exactly that program name starts
// it (scripts for one name are used in the order they were registered). `aukio::find_program` finds the name while a
// script for it exists. With nothing more said, the child writes nothing and runs until it is stopped; a terminate
// request ends it.
fn script(program: const u8[:]) -> Script { return Script { aukio::detail_sim_script_new(program) }; }

// The child writes `data` to descriptor `fd` (1 for stdout, 2 for stderr, or an extra pipe's descriptor) `at_ms`
// milliseconds of virtual time after it starts. Output to a stream that is not a pipe is dropped. When the parent has
// not read enough to make room, the rest follows as room appears.
fn script_output(s: Script, at_ms: i64, fd: i32, data: const u8[:]) {
    aukio::detail_sim_out_add(detail_script_check(s), at_ms, fd, data);
}

// The child exits with `code` `at_ms` milliseconds after it starts, closing its ends of every pipe.
fn script_exit(s: Script, at_ms: i64, code: i32) {
    let i = detail_script_check(s);
    aukio::detail_scripts[i].exit_ms = at_ms;
    aukio::detail_scripts[i].exit_code = code;
}

// The child exits with `code` as soon as the parent closes its stdin.
fn script_exit_on_eof(s: Script, code: i32) {
    let i = detail_script_check(s);
    aukio::detail_scripts[i].eof_exit = true;
    aukio::detail_scripts[i].eof_code = code;
}

// The child ignores terminate requests (`aukio::terminate_child`); only a kill ends it early.
fn script_ignore_terminate(s: Script) {
    aukio::detail_scripts[detail_script_check(s)].ignore_term = true;
}

// Whether the script was started by a spawn.
fn script_started(s: Script) -> bool { return aukio::detail_scripts[detail_script_check(s)].started; }

// Whether the script's child has ended.
fn script_ended(s: Script) -> bool { return aukio::detail_scripts[detail_script_check(s)].ended; }

// The arguments the child was started with, each followed by a line feed.
fn script_args(s: Script) -> const u8[:] {
    let i = detail_script_check(s);
    let sc .= aukio::detail_scripts[i];
    if sc.args_len == 0 { return aukio::detail_arena[0..0]; }
    return aukio::detail_arena[sc.args_off..sc.args_off + sc.args_len];
}

// Every byte the parent has written to the child's descriptor `fd` (0 for stdin, or an extra pipe to the child).
fn script_input(s: Script, fd: i32) -> const u8[:] { return aukio::detail_sim_input(detail_script_check(s), fd); }

// Whether the parent has closed the child's descriptor `fd` (0 for stdin).
fn script_input_closed(s: Script, fd: i32) -> bool {
    let i = detail_script_check(s);
    let k = aukio::detail_sim_end(i, fd);
    if k < 0 { return false; }
    return aukio::detail_scripts[i].ends[k].closed;
}
