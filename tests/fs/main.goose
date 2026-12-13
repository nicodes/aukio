// The file-system primitives on every system, driven by tools/run_tests.py, which builds the trees (links at every
// depth, links swapped in during a removal, read-only folders, very deep and very wide trees, odd names) and checks
// what is left. Each command prints one line.
//
//     goose run tests/fs/main.goose -- kind <path>
//     goose run tests/fs/main.goose -- private <path>
//     goose run tests/fs/main.goose -- remove <path> <max entries> <max depth>
//     goose run tests/fs/main.goose -- until-done <path> <entries per call>
//     goose run tests/fs/main.goose -- trylock <path>
//     goose run tests/fs/main.goose -- twice <path>
//     goose run tests/fs/main.goose -- hold <path> <milliseconds>
//     goose run tests/fs/main.goose -- hold-spawn <path> <program> [arguments]
import aukio from "../..";
import platform.aukio;
import os;

var failure: u8[4096] = [0; 4096];

fn number(text: const u8[:]) -> i64 {
    var v: i64 = 0;
    for b in text { v = v * 10 + (b - '0'); }
    return v;
}

fn show(r: aukio::Removed) {
    print("remove: ", r.end, " ", r.removed, " ", r.failed, " ", r.err, " '", failure[..r.failure_n], "'");
}

coro fn pause(ms: i64) yield aukio::Waits resume aukio::Event { aukio::sleep(ms); }

root struct Tasks { pauses: aukio::Cell<pause>[>..] = [] }
var tasks: Tasks = Tasks { .. };

fn main() {
    let a = args();
    assert(a.len >= 3);
    let cmd = a[1];
    let path = a[2];
    if cmd == "kind" {
        let k = aukio::path_kind(path);
        print("kind: ", k.err, " ", k.kind);
    } else if cmd == "private" {
        let c = aukio::create_private_dir(path);
        print("private: ", c.err == aukio::Err.Ok, " ", c.existed);
    } else if cmd == "remove" {
        show(aukio::remove_tree(path, aukio::TreeLimits { number(a[3]), number(a[4]) }, failure));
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
    } else if cmd == "trylock" {
        let l = aukio::try_lock_file(path);
        print("trylock: ", l.err);
        aukio::unlock_file(l.lock);
    } else if cmd == "twice" {
        let l = aukio::try_lock_file(path);
        let m = aukio::try_lock_file(path);
        print("twice: ", l.err, " ", m.err);
        aukio::unlock_file(l.lock);
        let n = aukio::try_lock_file(path);
        print("after unlock: ", n.err);
        aukio::unlock_file(n.lock);
        aukio::unlock_file(m.lock);
    } else if cmd == "hold" {
        let l = aukio::try_lock_file(path);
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
    } else {
        print("unknown command");
    }
}
