// main.goose: `aukio::remove_tree` on a tree that benchmarks/fs.py built, one removal per process (Aukio only: neither
// Tokio nor the Rust standard library has a removal that refuses to follow links, so there is no reference program).
//     goose build benchmarks/fs/main.goose -o aukio-fs
//     ./aukio-fs once <path> <max entries>       one call with that entry limit (max depth 1024); prints
//                                                `once: <end> <removed> <ns>`
//     ./aukio-fs loop <path> <entries per call>  the game-loop form, calling again while it returns EntryLimit; prints
//                                                `loop: <end> <calls> <removed> <total ns> <longest call ns>`
import aukio from "../..";
import platform.aukio;
import os;

var failure: u8[1024] = [0; 1024];

fn parse(s: const u8[:]) -> i64 {
    var p: i64 = 0;
    for i in s.len { p = p * 10 + (s[i] - '0'); }
    return p;
}

fn main() {
    let values = args();
    assert(values.len > 3);
    let path = values[2];
    let n = parse(values[3]);
    if values[1] == "once" {
        let t0 = aukio::now();
        let r = aukio::remove_tree(path, aukio::TreeLimits { n, 1024 }, failure);
        let took = aukio::now() - t0;
        print("once: ", r.end, " ", r.removed, " ", took);
        return;
    }
    var calls = 0;
    var removed = 0;
    var total:   i64 = 0;
    var longest: i64 = 0;
    var r = aukio::Removed { aukio::TreeEnd.EntryLimit, 0, 0, aukio::Err.Ok, 0, false };
    while r.end == aukio::TreeEnd.EntryLimit {
        let t0 = aukio::now();
        r = aukio::remove_tree(path, aukio::TreeLimits { n, 1024 }, failure);
        let took = aukio::now() - t0;
        calls += 1;
        removed += r.removed;
        total += took;
        if took > longest { longest = took; }
    }
    print("loop: ", r.end, " ", calls, " ", removed, " ", total, " ", longest);
}
