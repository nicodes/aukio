// The file-system primitives on every system, driven by tools/fs_tests.py, which builds the trees (links at every
// depth, links swapped in during a removal, read-only folders, mount points, very deep and very wide trees, odd names)
// and checks what is left. Each command prints one line, except the race commands, which print a summary.
//
//     goose run tests/fs/main.goose -- kind <path>
//     goose run tests/fs/main.goose -- private <path>
//     goose run tests/fs/main.goose -- owner <path>
//     goose run tests/fs/main.goose -- owner-as <path> <Linux file-system type>
//     goose run tests/fs/main.goose -- list <path>
//     goose run tests/fs/main.goose -- remove <path> <max entries> <max depth>
//     goose run tests/fs/main.goose -- hook <path> <kind> <folder name> <file path>
//     goose run tests/fs/main.goose -- remove-timed <path> <max entries>
//     goose run tests/fs/main.goose -- remove-repeat <path> <max entries> <calls>
//     goose run tests/fs/main.goose -- until-done <path> <entries per call>
//     goose run tests/fs/main.goose -- progress <path> <entries per call> <max depth> <most calls>
//     goose run tests/fs/main.goose -- private-check <path>
//     goose run tests/fs/main.goose -- trylock <path>
//     goose run tests/fs/main.goose -- twice <path>
//     goose run tests/fs/main.goose -- hold <path> <milliseconds>
//     goose run tests/fs/main.goose -- hold-spawn <path> <program> [arguments]
//     goose run tests/fs/main.goose -- stale-unlock <path a> <path b>
//     goose run tests/fs/main.goose -- stale-pipe <path> <this program>
//     goose run tests/fs/main.goose -- lock-forms <path>
//     goose run tests/fs/main.goose -- locked-remove <path>
//     goose run tests/fs/main.goose -- hold-remove <path> <milliseconds>
//     goose run tests/fs/main.goose -- race-starter <folder> <rounds>
//     goose run tests/fs/main.goose -- race-sweeper <folder> <rounds>
//     goose run tests/fs/main.goose -- say <word>
import aukio from "../..";
import platform.aukio;
import os;

var failure: u8[4096] = [0; 4096];
var line:    u8[256]  = [0; 256];

fn number(text: const u8[:]) -> i64 {
    var v: i64 = 0;
    for b in text { v = v * 10 + (b - '0'); }
    return v;
}

fn show(r: aukio::Removed) {
    print("remove: ", r.end, " ", r.removed, " ", r.failed, " ", r.err, " '", failure[..r.failure_n], "' ", r.stopped);
}

// `folder`/p<i>, and with ".lock" after it when `lock`.
fn name_of(folder: const u8[:], i: i64, lock: bool) -> u8[>..] {
    var s: u8[>..] = [];
    s.append(folder);
    s.append("/p");
    format(s, i);
    if lock { s.append(".lock"); }
    return s;
}

coro fn pause(ms: i64) yield aukio::Waits resume aukio::Event { aukio::sleep(ms); }

// Takes a lock, keeps a copy, releases it, starts a child with a piped standard output (whose pipe gets the
// descriptor number the lock had, on Linux and macOS), releases the stale copy again, and reads the child's line: the
// pipe must still work.
coro fn stale_pipe(path: const u8[:], program: const u8[:]) yield aukio::Waits resume aukio::Event {
    var l = aukio::try_lock_file(path);
    let copy = l.lock;
    aukio::unlock_file(l.lock);
    let cmd = aukio::command(program);
    aukio::arg(cmd, "say");
    aukio::arg(cmd, "hello");
    aukio::set_stdout(cmd, aukio::Stdio.Pipe);
    var c = cmd;
    let s = aukio::spawn_process(c);
    var stale = copy;
    aukio::unlock_file(stale);
    let r = aukio::read_line(s.child.stdout, line);
    print("stale-pipe: ", l.err, " ", s.err, " ", r.err, " '", line[..r.n], "'");
    let e = aukio::wait_child(s.child);
    aukio::release_child(s.child);
}

root struct Tasks {
    pauses: aukio::Cell<pause>[>..]      = [],
    pipes:  aukio::Cell<stale_pipe>[>..] = [],
}
var tasks: Tasks = Tasks { .. };

// The starter of the lock race: for every round, a new name, its lock taken first (again while a sweeper holds it),
// then its folder; four live folders at a time, each checked every round to be there with its lock file while it is
// held; the oldest is then abandoned (unlocked and left, like a process that died), which the sweepers clean up.
fn race_starter(folder: const u8[:], rounds: i64) {
    var live:  aukio::FileLock[>..] = [];
    var ids:   i64[>..]             = [];
    var again: i64                  = 0;
    var bad:   i64                  = 0;
    for i in rounds {
        var got = false;
        for t in 1000 {
            let l = aukio::try_lock_file(name_of(folder, i, true));
            if l.err == aukio::Err.Ok {
                live.push(l.lock);
                got = true;
                break;
            }
            guard l.err == aukio::Err.Again else {
                print("race-starter: lock failed ", l.err);
                return;
            }
            again += 1;
        }
        guard got else {
            print("race-starter: never got the lock of ", i);
            return;
        }
        ids.push(i);
        let c = aukio::create_private_dir(name_of(folder, i, false));
        if c.err != aukio::Err.Ok {
            print("race-starter: VIOLATION folder ", i, " could not be made: ", c.err, " existed ", c.existed);
            bad += 1;
        }
        for k in ids.len {
            let f = aukio::path_kind(name_of(folder, ids[k], false));
            let g = aukio::path_kind(name_of(folder, ids[k], true));
            if f.kind != aukio::PathKind.Folder || g.kind != aukio::PathKind.File {
                print("race-starter: VIOLATION live ", ids[k], " folder ", f.kind, " lock file ", g.kind);
                bad += 1;
            }
        }
        if ids.len > 4 {
            var old = live[0];
            aukio::unlock_file(old);
            for k in ids.len - 1 {
                live[k] = live[k + 1];
                ids[k] = ids[k + 1];
            }
            live.resize(live.len - 1);
            ids.resize(ids.len - 1);
        }
    }
    for k in live.len {
        var l = live[k];
        aukio::unlock_file(l);
    }
    print("race-starter: ", rounds, " rounds, ", again, " retries, ", bad, " violations");
}

// One sweep of name `i` of the lock race: if its lock can be taken, its folder is removed and then its lock file,
// through the lock, as the guide's recipe says. Counts go into `counts`: folders removed, lock files removed, lock files
// that were no longer the locked one, folders that could not be removed.
fn sweep_one(folder: const u8[:], i: i64, counts: i64[4]&, fail: u8[:]) {
    let lp = name_of(folder, i, true);
    var l = aukio::try_lock_file(lp);
    if l.err != aukio::Err.Ok { return; }
    let r = aukio::remove_tree(name_of(folder, i, false), aukio::TreeLimits {}, fail);
    if r.end == aukio::TreeEnd.Done { counts[0] += 1; }
    if r.end == aukio::TreeEnd.Done || r.end == aukio::TreeEnd.Missing {
        if aukio::remove_locked_file(l.lock, lp) == aukio::Err.Ok { counts[1] += 1; } else { counts[2] += 1; }
    } else {
        counts[3] += 1;
        aukio::unlock_file(l.lock);
    }
}

// A sweeper of the lock race, as hostile as the recipe allows: it follows the starter's newest folder and tries the
// locks of the names around it, the next three included, so it often creates, locks and removes a lock file just as
// the starter opens it; every 64 rounds, and once more after `<folder>/stop` appears, it sweeps every name.
fn race_sweeper(folder: const u8[:], rounds: i64) {
    var stop: u8[>..] = [];
    stop.append(folder);
    stop.append("/stop");
    var counts: i64[4] = [0, 0, 0, 0];
    var front = 0;
    var iterations = 0;
    var fail: u8[256] = [0; 256];
    loop {
        iterations += 1;
        let last = aukio::path_kind(stop).kind == aukio::PathKind.File;
        while front + 2 < rounds && (aukio::path_kind(name_of(folder, front + 1, false)).kind == aukio::PathKind.Folder
                                     || aukio::path_kind(name_of(folder, front + 2, false)).kind == aukio::PathKind.Folder) {
            front += 1;
        }
        let full = last || iterations % 64 == 0;
        let lo = if full { 0 } else { max(0, front - 5) };
        let hi = if full { rounds } else { min(rounds, front + 4) };
        for i in hi - lo { sweep_one(folder, lo + i, counts, fail); }
        if last { break; }
    }
    print("race-sweeper: ", iterations, " rounds, ", counts[0], " folders removed, ", counts[1], " lock files removed, ",
          counts[2], " not the locked file, ", counts[3], " ended otherwise");
}

fn main() {
    let a = args();
    assert(a.len >= 3);
    let cmd = a[1];
    let path = a[2];
    if cmd == "kind" {
        let k = aukio::path_kind(path);
        print("kind: ", k.err, " ", k.kind);
    } else if cmd == "owner" {
        let o = aukio::path_owner(path);
        print("owner: ", o.err, " ", o.kind, " ", o.owner, " ", o.sticky);
    } else if cmd == "owner-as" {
        // As if the path were on a file system of the given type (Linux `statfs.f_type`).
        aukio::detail_fs_type_test = number(a[3]);
        let o = aukio::path_owner(path);
        print("owner: ", o.err, " ", o.kind, " ", o.owner, " ", o.sticky);
    } else if cmd == "read-link" {
        // The target in hexadecimal, so any bytes come through any console.
        var target: u8[>..] = [];
        let e = aukio::read_link(path, target);
        var hex: u8[>..] = [];
        let digits = "0123456789abcdef";
        for b in target {
            hex.push(digits[(b >> 4) as i64]);
            hex.push(digits[(b & 15) as i64]);
        }
        print("link: ", e, " ", target.len, " ", hex[..]);
    } else if cmd == "list" {
        // The whole listing, a bounded read at a time: the open's result, then how many names, in how many calls, the
        // most one call gave, the bytes of all names, the end's result, and whether a closed copy is refused.
        let o = aukio::open_folder(path);
        if o.err != aukio::Err.Ok {
            print("list: ", o.err);
        } else {
            var f = o.folder;
            let copy = o.folder;
            var names:  u8[>..]  = [];
            var bounds: i64[>..] = [];
            var calls = 0;
            var most = 0;
            var e = aukio::Err.Ok;
            loop {
                let before = bounds.len / 2;
                let l = aukio::read_folder(f, names, bounds);
                calls += 1;
                assert(l.names == bounds.len / 2 - before);
                if l.names > most { most = l.names; }
                e = l.err;
                if l.ended { break; }
            }
            aukio::close_folder(f);
            var stale = copy;
            let after = aukio::read_folder(stale, names, bounds);
            print("list: ", o.err, " ", bounds.len / 2, " ", calls, " ", most, " ", names.len, " ", e, " ", after.err);
        }
    } else if cmd == "private" {
        let c = aukio::create_private_dir(path);
        print("private: ", c.err == aukio::Err.Ok, " ", c.existed, " ", c.err);
    } else if cmd == "remove" {
        show(aukio::remove_tree(path, aukio::TreeLimits { number(a[3]), number(a[4]) }, failure));
    } else if cmd == "remove-timed" {
        // One call, with the time it took inside this process (milliseconds), after the line `show` prints.
        let t0 = aukio::now();
        let r = aukio::remove_tree(path, aukio::TreeLimits { number(a[3]), 64 }, failure);
        let took = aukio::now() - t0;
        show(r);
        print("took: ", took / 1000000);
    } else if cmd == "hook" {
        // One removal with the test hook set: the walk changes its own tree at one chosen moment (see
        // `aukio::detail_fs_test_hook`), standing in for another process that does it at that moment.
        aukio::detail_fs_test_hook(number(a[3]), a[4], a[5]);
        show(aukio::remove_tree(path, aukio::TreeLimits {}, failure));
    } else if cmd == "remove-repeat" {
        // The same small call many times: its cost must not grow with the size of the folder.
        var total = 0;
        var last = aukio::TreeEnd.Done;
        for k in number(a[4]) {
            let r = aukio::remove_tree(path, aukio::TreeLimits { number(a[3]), 64 }, failure);
            total += r.removed;
            last = r.end;
        }
        print("remove-repeat: ", last, " ", total);
    } else if cmd == "until-done" {
        // The incremental form: a small entry limit per call until the tree is gone.
        var calls = 0;
        var total = 0;
        loop {
            calls += 1;
            let r = aukio::remove_tree(path, aukio::TreeLimits { number(a[3]), 64 }, failure);
            total += r.removed;
            if r.end != aukio::TreeEnd.EntryLimit {
                print("until-done: ", r.end, " ", total, " ", calls > 1);
                break;
            }
        }
    } else if cmd == "progress" {
        // The game-loop form: call again while the result is EntryLimit. Every EntryLimit call must have removed
        // something, or the loop never ends.
        var calls = 0;
        var total = 0;
        var stalled = 0;
        var r = aukio::Removed { aukio::TreeEnd.EntryLimit, 0, 0, aukio::Err.Ok, 0, false };
        while calls < number(a[5]) && r.end == aukio::TreeEnd.EntryLimit {
            calls += 1;
            r = aukio::remove_tree(path, aukio::TreeLimits { number(a[3]), number(a[4]) }, failure);
            total += r.removed;
            if r.end == aukio::TreeEnd.EntryLimit && r.removed == 0 { stalled += 1; }
        }
        print("progress: ", r.end, " ", calls, " ", total, " ", stalled, " ", r.stopped, " ", r.failed, " ", r.err);
    } else if cmd == "private-check" {
        // The check create_private_dir makes right after its mkdir, on a folder that is already there: what the call
        // sees when someone swaps one of the user's folders in at that moment.
        print("private-check: ", aukio::detail_private_check(path));
    } else if cmd == "trylock" {
        var l = aukio::try_lock_file(path);
        print("trylock: ", l.err);
        aukio::unlock_file(l.lock);
    } else if cmd == "twice" {
        var l = aukio::try_lock_file(path);
        var m = aukio::try_lock_file(path);
        print("twice: ", l.err, " ", m.err);
        aukio::unlock_file(l.lock);
        var n = aukio::try_lock_file(path);
        print("after unlock: ", n.err);
        aukio::unlock_file(n.lock);
        aukio::unlock_file(m.lock);
    } else if cmd == "hold" {
        var l = aukio::try_lock_file(path);
        print("hold: ", l.err);
        aukio::spawn_detached(tasks, pause { number(a[3]) });
        aukio::run(tasks);
        aukio::unlock_file(l.lock);
    } else if cmd == "hold-spawn" {
        // Takes the lock, starts a child that outlives this program, and exits without unlocking: the lock must end
        // with this process, not live on in the child.
        let l = aukio::try_lock_file(path);
        let c = aukio::command(a[3]);
        for k in a.len - 4 { aukio::arg(c, a[4 + k]); }
        var cc = c;
        let s = aukio::spawn_process(cc);
        print("hold-spawn: ", l.err, " ", s.err, " ", aukio::child_id(s.child));
    } else if cmd == "stale-unlock" {
        // Release a lock, take another (which gets the same descriptor number on Linux and macOS), then release stale
        // copies of the first: the second must stay held.
        var l = aukio::try_lock_file(path);
        let copy = l.lock;
        aukio::unlock_file(l.lock);
        var m = aukio::try_lock_file(a[3]);
        var stale = copy;
        aukio::unlock_file(stale);
        var stale2 = copy;
        aukio::unlock_file(stale2);
        aukio::unlock_file(l.lock);
        var none = aukio::FileLock {};
        aukio::unlock_file(none);
        var probe = aukio::try_lock_file(a[3]);
        print("stale-unlock: ", l.err, " ", m.err, " ", m.lock.handle == copy.handle, " ", probe.err);
        aukio::unlock_file(probe.lock);
        aukio::unlock_file(m.lock);
        var after = aukio::try_lock_file(a[3]);
        print("after: ", after.err);
        aukio::unlock_file(after.lock);
    } else if cmd == "stale-pipe" {
        aukio::spawn_detached(tasks, stale_pipe { path, a[3] });
        aukio::run(tasks);
    } else if cmd == "lock-forms" {
        // A lock taken through one form of a path and removed through another: `<path>` then `<path>/`.
        var l = aukio::try_lock_file(path);
        var slash: u8[>..] = [];
        slash.append(path);
        slash.push('/');
        print("lock-forms: ", l.err, " ", aukio::remove_locked_file(l.lock, slash[..]));
    } else if cmd == "locked-remove" {
        var l = aukio::try_lock_file(path);
        let copy = l.lock;
        let e = aukio::remove_locked_file(l.lock, path);
        var stale = copy;
        let again = aukio::remove_locked_file(stale, path);
        let k = aukio::path_kind(path);
        var probe = aukio::try_lock_file(path);
        print("locked-remove: ", l.err, " ", e, " ", again, " ", k.kind, " ", probe.err);
        aukio::remove_locked_file(probe.lock, path);
    } else if cmd == "hold-remove" {
        // Holds the lock while the harness replaces the file, then tries to remove it: the replacement must stay.
        var l = aukio::try_lock_file(path);
        print("hold-remove: ", l.err);
        aukio::spawn_detached(tasks, pause { number(a[3]) });
        aukio::run(tasks);
        print("removed: ", aukio::remove_locked_file(l.lock, path));
    } else if cmd == "race-starter" {
        race_starter(path, number(a[3]));
    } else if cmd == "race-sweeper" {
        race_sweeper(path, number(a[3]));
    } else if cmd == "say" {
        print(path);
    } else {
        print("unknown command");
    }
}
