namespace aukio;
import os;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.arena;
import src.io.os;

// Child processes, part one: the command a child is started from, and finding programs. A `Command` is a small handle
// to a record the runtime keeps: the program, its arguments, environment changes and working directory are packed into
// one arena chunk, and the stdio and extra-pipe choices sit in the record. `aukio::spawn_process` uses a command up;
// `aukio::discard_command` drops one that is not started.

// How one standard stream of a child is connected. `Null`, the default for all three, gives the child the system's
// null device: reading finds the end at once and writing goes nowhere. `Pipe` connects the stream to the parent through
// a `Pipe` in `Child`. `Inherit` shares the parent's own stream; a child of a full-screen terminal program then reads
// the program's keys and writes over its screen, so use it only on purpose.
enum Stdio { Null, Pipe, Inherit }

// Which way an extra pipe (`aukio::extra_pipe`) carries bytes: to the child (the parent writes) or from it (the parent
// reads).
enum Flow { ToChild, FromChild }

// A command to start a child process from: made by `aukio::command`, filled by `aukio::arg`, `aukio::set_env` and the
// other builder functions, and used up by `aukio::spawn_process` or `aukio::discard_command`. A flat handle: copies
// name the same command.
struct Command { id: u64 = 0 }

// The parent's end of a pipe to or from a child: a standard stream (`Child.stdin`, `stdout`, `stderr`) or an extra
// pipe. Read it with `aukio::read_pipe`, `aukio::read_until` or `aukio::read_line`; write it with
// `aukio::write_pipe` or `aukio::write_pipe_all`; close it with `aukio::close_pipe`. The source is 0 when the stream is
// not a pipe or was closed.
struct Pipe { source: u64 = 0 }

// What `aukio::extra_pipe` returns: the error, the parent's end, and the number the child knows the pipe by. On Linux
// and macOS that number is the descriptor the child finds the pipe on (the one asked for); on Windows it is the value
// of the inherited pipe handle, which some programs take on their command line, and the pipe is also the C runtime
// descriptor asked for. Pass `number` to a program that wants it; pass the descriptor number to one that expects a
// fixed descriptor.
struct ExtraPipe { err: Err, pipe: Pipe, number: i64 }

// What `aukio::find_program` returns: the error (`Err.NotFound`, or `Err.Invalid` when the name is empty or the
// buffer too short) and the length of the path it wrote.
struct Found { err: Err, n: i64 }

// The most extra pipes one command may declare.
let detail_MAX_EXTRA: i64 = 8;

// The tags of the records packed into a command's chunk: each is a tag byte, a 32-bit little-endian length and the
// bytes. An environment change to set is an `S` record (the name) followed by a `V` record (the value).
let detail_TAG_PROGRAM: u8 = 80;
let detail_TAG_ARG:     u8 = 65;
let detail_TAG_SET:     u8 = 83;
let detail_TAG_VALUE:   u8 = 86;
let detail_TAG_REMOVE:  u8 = 82;
let detail_TAG_CLEAR:   u8 = 88;
let detail_TAG_DIR:     u8 = 67;

// One extra pipe a command declares: the descriptor in the child, the direction, the parent's end (a source handle)
// and the child's end (a backend descriptor or handle on the real backend, a source handle under the simulation).
struct detail_Extra { child_fd: i32 = -1, to_child: bool = false, source: u64 = 0, child_end: i64 = -1 }

struct detail_Cmd {
    used:       bool              = false,
    generation: u32               = 1,
    next_free:  i32               = -1,
    off:        i64               = -1,
    cap:        i64               = 0,
    len:        i64               = 0,
    stdio:      u8[3]             = [0; 3],
    extras:     detail_Extra[..8] = [],
}

var detail_cmds:      detail_Cmd[>..] = [];
var detail_cmd_free:  i32             = -1;
var detail_cmd_count: i64             = 0;

fn detail_cmd_reset() {
    detail_cmds.clear();
    detail_cmd_free = -1;
    detail_cmd_count = 0;
}

fn detail_cmd_handle(i: i64) -> u64 { return ((detail_cmds[i].generation as u64) << 32) | (i as u64); }

// The index a command handle names; stops the program when the command was used up or discarded.
fn detail_cmd_check(cmd: Command) -> i64 {
    detail_require(cmd.id != 0, "aukio: an empty, started or discarded command was used");
    let i = (cmd.id & 4294967295) as i64;
    detail_require(i < detail_cmds.len && detail_cmds[i].used && detail_cmds[i].generation == ((cmd.id >> 32) as! u32),
                   "aukio: a started or discarded command was used");
    return i;
}

// Appends one record to the command's chunk, moving the chunk to a larger one when it is full.
fn detail_cmd_put(i: i64, tag: u8, text: const u8[:]) {
    let need = detail_cmds[i].len + 5 + text.len;
    if need > detail_cmds[i].cap {
        let cap = detail_arena_cap(max(need, 256));
        let off = detail_arena_alloc(cap);
        let c .= detail_cmds[i];
        if c.len > 0 { copy_bytes(detail_arena[off..off + c.len], detail_arena[c.off..c.off + c.len]); }
        detail_arena_release(c.off, c.cap);
        c.off = off;
        c.cap = cap;
    }
    let c .= detail_cmds[i];
    let at = c.off + c.len;
    detail_arena[at] = tag;
    let n = text.len as! u64;
    for k in 4 { detail_arena[at + 1 + k] = ((n >> (8 * k)) & 255) as! u8; }
    if text.len > 0 { copy_bytes(detail_arena[at + 5..at + 5 + text.len], text); }
    c.len = need;
}

// The packed records of a command.
fn detail_cmd_bytes(i: i64) -> const u8[:] {
    let c .= detail_cmds[i];
    if c.len == 0 { return detail_arena[0..0]; }
    return detail_arena[c.off..c.off + c.len];
}

// The record at `at` of packed command bytes: its tag, and where its text starts and ends. Returns the position of the
// next record, or -1 at the end. Backends walk a command with it.
fn detail_cmd_next(bytes: const u8[:], at: i64, tag: u8&, from: i64&, to: i64&) -> i64 {
    if at + 5 > bytes.len { return -1; }
    tag = bytes[at];
    var n: i64 = 0;
    for k in 4 { n = n | ((bytes[at + 1 + k] as i64) << (8 * k)); }
    from = at + 5;
    to = at + 5 + n;
    return to;
}

// Frees a command's record. Extra pipes it still owns are closed by the caller first.
fn detail_cmd_release(i: i64) {
    let c .= detail_cmds[i];
    detail_arena_release(c.off, c.cap);
    c.off = -1;
    c.cap = 0;
    c.len = 0;
    c.extras.clear();
    c.used = false;
    c.generation += 1;
    if c.generation == 0 { c.generation = 1; }
    c.next_free = detail_cmd_free;
    detail_cmd_free = i as i32;
    detail_cmd_count -= 1;
}

// A command that starts `program`: a name looked up on `PATH` as the shell does (`aukio::find_program`), or a path
// with a directory separator, taken as it is. With no other settings the child gets no arguments, the parent's
// environment and working directory, and the null device as its three standard streams. Never waits.
fn command(program: const u8[:]) -> Command {
    var i = detail_cmd_free;
    if i >= 0 {
        detail_cmd_free = detail_cmds[i as i64].next_free;
    } else {
        detail_cmds.push(detail_Cmd {});
        i = (detail_cmds.len - 1) as i32;
    }
    let c .= detail_cmds[i as i64];
    c.used = true;
    c.next_free = -1;
    c.off = -1;
    c.cap = 0;
    c.len = 0;
    for k in 3 { c.stdio[k] = 0; }
    c.extras.clear();
    detail_cmd_count += 1;
    detail_cmd_put(i, detail_TAG_PROGRAM, program);
    return Command { detail_cmd_handle(i) };
}

// Adds one argument. Arguments reach the program exactly as given, one by one, on every system: no shell splits or
// expands them (on Windows Aukio quotes them the way the C runtime's parser takes them apart again).
fn arg(cmd: Command, value: const u8[:]) {
    detail_cmd_put(detail_cmd_check(cmd), detail_TAG_ARG, value);
}

// Sets the environment variable `name` to `value` in the child. Changes apply in order on top of the parent's
// environment (or of an empty one after `aukio::clear_env`). A `PATH` set here is also where the program is looked up.
fn set_env(cmd: Command, name: const u8[:], value: const u8[:]) {
    let i = detail_cmd_check(cmd);
    detail_cmd_put(i, detail_TAG_SET, name);
    detail_cmd_put(i, detail_TAG_VALUE, value);
}

// Removes the environment variable `name` from the child's environment.
fn remove_env(cmd: Command, name: const u8[:]) {
    detail_cmd_put(detail_cmd_check(cmd), detail_TAG_REMOVE, name);
}

// Starts the child's environment empty instead of from the parent's; later `aukio::set_env` calls add to it.
fn clear_env(cmd: Command) {
    detail_cmd_put(detail_cmd_check(cmd), detail_TAG_CLEAR, "");
}

// Starts the child in directory `dir` instead of the parent's working directory. A relative `dir` is taken from the
// parent's working directory. The program is still found from the parent's working directory, as are relative PATH
// entries: the runtime runs it by its absolute path. A directory that does not exist makes `aukio::spawn_process`
// return `Err.Invalid`.
fn current_dir(cmd: Command, dir: const u8[:]) {
    detail_cmd_put(detail_cmd_check(cmd), detail_TAG_DIR, dir);
}

fn detail_stdio_code(mode: Stdio) -> u8 {
    return match mode { Null => 0, Pipe => 1, Inherit => 2 };
}

// Connects the child's standard input: `Stdio.Null` (the default), `Stdio.Pipe` or `Stdio.Inherit`.
fn set_stdin(cmd: Command, mode: Stdio) { detail_cmds[detail_cmd_check(cmd)].stdio[0] = detail_stdio_code(mode); }

// Connects the child's standard output: `Stdio.Null` (the default), `Stdio.Pipe` or `Stdio.Inherit`.
fn set_stdout(cmd: Command, mode: Stdio) { detail_cmds[detail_cmd_check(cmd)].stdio[1] = detail_stdio_code(mode); }

// Connects the child's standard error: `Stdio.Null` (the default), `Stdio.Pipe` or `Stdio.Inherit`.
fn set_stderr(cmd: Command, mode: Stdio) { detail_cmds[detail_cmd_check(cmd)].stdio[2] = detail_stdio_code(mode); }

// Declares one more pipe between parent and child besides the standard streams, found in the child on descriptor
// `child_fd` (3 or more): `Flow.ToChild` makes the parent the writer, `Flow.FromChild` the reader. The pipe exists from
// now on, so `number` can go into an argument before the child starts (see `ExtraPipe`). The child inherits only its
// own standard streams and the extra pipes of its command; every other descriptor or handle of the parent stays out of
// it. At most eight per command. The parent's end belongs to the caller once the child started: close it with
// `aukio::close_pipe` (`aukio::release_child` closes it too). `Err.Invalid` for a descriptor below 3, above 255 or
// declared twice.
fn extra_pipe(cmd: Command, child_fd: i32, flow: Flow) -> ExtraPipe {
    let i = detail_cmd_check(cmd);
    let to_child = match flow { ToChild => true, FromChild => false };
    if child_fd < 3 || child_fd > 255 || detail_cmds[i].extras.len >= detail_MAX_EXTRA {
        return ExtraPipe { Err.Invalid, Pipe {}, -1 };
    }
    for e in detail_cmds[i].extras { if e.child_fd == child_fd { return ExtraPipe { Err.Invalid, Pipe {}, -1 }; } }
    var parent:    u64 = 0;
    var child_end: i64 = -1;
    var number:    i64 = child_fd;
    if detail_real {
        detail_os_ensure();
        let r = detail_ospipe_open(!to_child, parent, child_end);
        if r != Err.Ok { return ExtraPipe { r, Pipe {}, -1 }; }
        number = aukio_sys::child_number(child_end, child_fd);
    } else {
        var a: u64 = 0;
        var b: u64 = 0;
        detail_pipe_open(detail_sim_capacity, a, b);
        parent = a;
        child_end = b as! i64;
    }
    detail_cmds[i].extras.push(detail_Extra { child_fd, to_child, parent, child_end });
    return ExtraPipe { Err.Ok, Pipe { parent }, number };
}

// Drops a command that will not be started, closing the extra pipes it declared. Later use of the handle stops the
// program.
fn discard_command(cmd: Command&) {
    let i = detail_cmd_check(cmd);
    for e in detail_cmds[i].extras {
        if detail_source_live(e.source) { detail_pipe_close_any(e.source); }
        detail_child_end_close(e.child_end);
    }
    detail_cmd_release(i);
    cmd.id = 0;
}

// Closes the child's end of an extra pipe in the parent (after a start, or when the command is dropped).
fn detail_child_end_close(end: i64) {
    if end < 0 { return; }
    if detail_real {
        aukio_sys::child_end_close(end);
    } else if detail_source_live(end as! u64) {
        detail_pipe_close(end as! u64);
    }
}

// ---- finding programs ----

// True when a path names a program in itself (it holds a directory separator) rather than a name to look up.
fn detail_has_separator(name: const u8[:]) -> bool {
    for c in name {
        if c == '/' { return true; }
        if aukio_sys::WINDOWS_PATHS && (c == '\\' || c == ':') { return true; }
    }
    return false;
}

// True when the name's last component already has an extension (Windows only adds one when it has none).
fn detail_has_extension(name: const u8[:]) -> bool {
    var i = name.len - 1;
    while i >= 0 {
        if name[i] == '.' { return true; }
        if name[i] == '/' || name[i] == '\\' { return false; }
        i -= 1;
    }
    return false;
}

// Tries `dir/name` (and `dir/name` plus each extension on Windows) and writes the first program found into `out`.
fn detail_try_dir(dir: const u8[:], name: const u8[:], exts: const u8[:], out: u8[:]) -> Found {
    var path: u8[>..] = [];
    if dir.len > 0 {
        path.append(dir);
        let last = dir[dir.len - 1];
        if last != '/' && !(aukio_sys::WINDOWS_PATHS && last == '\\') { path.push(if aukio_sys::WINDOWS_PATHS { '\\' } else { '/' }); }
    }
    path.append(name);
    let base = path.len;
    if !aukio_sys::WINDOWS_PATHS || detail_has_extension(name) {
        if aukio_sys::is_program(path) { return detail_found(path, out); }
        if !aukio_sys::WINDOWS_PATHS { return Found { Err.NotFound, 0 }; }
    }
    // Windows: the extensions in PATHEXT, in order.
    var at = 0;
    while at <= exts.len {
        var end = at;
        while end < exts.len && exts[end] != ';' { end += 1; }
        if end > at {
            while path.len > base { path.pop(); }
            path.append(exts[at..end]);
            if aukio_sys::is_program(path) { return detail_found(path, out); }
        }
        at = end + 1;
    }
    return Found { Err.NotFound, 0 };
}

// The program found at `path`, as an absolute path, so a child started in another directory runs this program.
fn detail_found(path: const u8[:], out: u8[:]) -> Found {
    var full: u8[>..] = [];
    if !aukio_sys::absolute(path, full) { return Found { Err.NotFound, 0 }; }
    if full.len > out.len { return Found { Err.Invalid, full.len }; }
    copy_bytes(out, full);
    return Found { Err.Ok, full.len };
}

// The PATH a command's program is looked up in: the last `PATH` the command sets, none after a clear that is not
// followed by one, or the parent's.
fn detail_search_path(bytes: const u8[:], out: u8[>..]&) -> bool {
    var set = false;
    var cleared = false;
    var at = 0;
    var tag: u8 = 0;
    var from = 0;
    var to = 0;
    while at >= 0 {
        at = detail_cmd_next(bytes, at, tag, from, to);
        if at < 0 { break; }
        if tag == detail_TAG_CLEAR { cleared = true; set = false; out.clear(); }
        if (tag == detail_TAG_SET || tag == detail_TAG_REMOVE) && detail_env_name_is(bytes[from..to], "PATH") {
            out.clear();
            set = false;
            if tag == detail_TAG_SET {
                var t2: u8 = 0;
                var f2 = 0;
                var e2 = 0;
                let after = detail_cmd_next(bytes, at, t2, f2, e2);
                if after >= 0 && t2 == detail_TAG_VALUE {
                    out.append(bytes[f2..e2]);
                    set = true;
                }
            } else {
                cleared = true;
            }
        }
    }
    if set { return true; }
    if cleared { return false; }
    return env("PATH", out);
}

// Whether an environment name is `want`: exactly on Unix, ignoring ASCII case on Windows.
fn detail_env_name_is(name: const u8[:], want: const u8[:]) -> bool {
    if name.len != want.len { return false; }
    for k in name.len {
        var a = name[k];
        var b = want[k];
        if aukio_sys::WINDOWS_PATHS {
            if a >= 'a' && a <= 'z' { a -= 32; }
            if b >= 'a' && b <= 'z' { b -= 32; }
        }
        if a != b { return false; }
    }
    return true;
}

// Looks `name` up as a command would and writes the absolute path of the program into `out`, without running anything:
// for an app to see whether an optional tool is installed. A name with a directory separator is checked as it is;
// any other is searched for in the directories of `PATH`, in order (on Windows with each extension of `PATHEXT` when
// the name has none). Never waits. `Err.NotFound` when there is no such program, `Err.Invalid` when the name is empty
// or holds a NUL byte, or when `out` is too short (then `n` is the length needed). Under the simulation backend a
// program is found when a script is registered for its name, and the path is the name.
fn find_program(name: const u8[:], out: u8[:]) -> Found {
    if name.len == 0 { return Found { Err.Invalid, 0 }; }
    for c in name { if c == 0 { return Found { Err.Invalid, 0 }; } }
    if !detail_real {
        if !detail_sim_script_exists(name) { return Found { Err.NotFound, 0 }; }
        if name.len > out.len { return Found { Err.Invalid, name.len }; }
        copy_bytes(out, name);
        return Found { Err.Ok, name.len };
    }
    var search: u8[>..] = [];
    let have = env("PATH", search);
    return detail_find_in(name, search, have, out);
}

// The search behind `find_program`, with the PATH given.
fn detail_find_in(name: const u8[:], search: const u8[:], have: bool, out: u8[:]) -> Found {
    var exts: u8[>..] = [];
    if aukio_sys::WINDOWS_PATHS && !env("PATHEXT", exts) { exts.append(".COM;.EXE;.BAT;.CMD"); }
    if detail_has_separator(name) { return detail_try_dir("", name, exts, out); }
    if !have { return Found { Err.NotFound, 0 }; }
    let sep: u8 = if aukio_sys::WINDOWS_PATHS { ';' } else { ':' };
    var at = 0;
    while at <= search.len {
        var end = at;
        while end < search.len && search[end] != sep { end += 1; }
        // An empty entry is the current directory on Unix; Windows skips it.
        if end > at || !aukio_sys::WINDOWS_PATHS {
            var dir: u8[>..] = [];
            if end > at { dir.append(search[at..end]); } else { dir.append("."); }
            // Quotes around a Windows PATH entry are not part of the directory.
            if aukio_sys::WINDOWS_PATHS && dir.len >= 2 && dir[0] == '"' && dir[dir.len - 1] == '"' {
                var bare: u8[>..] = [];
                bare.append(dir[1..dir.len - 1]);
                let f = detail_try_dir(bare, name, exts, out);
                if f.err != Err.NotFound { return f; }
            } else {
                let f = detail_try_dir(dir, name, exts, out);
                if f.err != Err.NotFound { return f; }
            }
        }
        at = end + 1;
    }
    return Found { Err.NotFound, 0 };
}
