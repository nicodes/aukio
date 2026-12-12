namespace aukio;
import src.types.types;
import src.core.state;

// A byte arena for runtime-owned buffers whose size is known only at run time: the packed text of a command under
// construction and the read-ahead buffer of each pipe. Goose has no array of growable arrays (draft 69), so every such
// buffer is a chunk of this one array. Chunks are powers of two from 64 bytes, kept on one free list per size (the
// next free chunk's offset sits in a free chunk's first eight bytes). The arena only grows, by `append`, so it never
// moves and a slice of it stays valid while it grows.

var detail_arena:      u8[>..]   = [];
var detail_arena_free: i64[48]   = [-1; 48];
var detail_arena_zero: u8[65536] = [0; 65536];
// Bytes held in chunks that are in use, for tests (`aukio_testing::held` counts pipes, not bytes).
var detail_arena_used: i64 = 0;

fn detail_arena_reset() {
    for c in 48 { detail_arena_free[c] = -1; }
    detail_arena_used = 0;
}

// The size class of a chunk that holds `n` bytes: its capacity is `1 << class`.
fn detail_arena_class(n: i64) -> i64 {
    var c: i64 = 6;
    while ((1 as i64) << c) < n { c += 1; }
    detail_require(c < 48, "aukio: a buffer of more than 2^47 bytes was asked for");
    return c;
}

// The capacity of the chunk `detail_arena_alloc(n)` hands out.
fn detail_arena_cap(n: i64) -> i64 { return (1 as i64) << detail_arena_class(n); }

fn detail_arena_get64(off: i64) -> i64 {
    var v: u64 = 0;
    for i in 8 { v = v | ((detail_arena[off + i] as u64) << (8 * i)); }
    return v as! i64;
}

fn detail_arena_put64(off: i64, value: i64) {
    let v = value as! u64;
    for i in 8 { detail_arena[off + i] = ((v >> (8 * i)) & 255) as! u8; }
}

// A chunk of at least `n` bytes; returns its offset in `detail_arena`. Its capacity is `detail_arena_cap(n)`. A reused
// chunk keeps whatever bytes it held.
fn detail_arena_alloc(n: i64) -> i64 {
    let c = detail_arena_class(n);
    let size = (1 as i64) << c;
    detail_arena_used += size;
    let head = detail_arena_free[c];
    if head >= 0 {
        detail_arena_free[c] = detail_arena_get64(head);
        return head;
    }
    let off = detail_arena.len;
    var left = size;
    while left > 0 {
        let k = min(left, 65536);
        detail_arena.append(detail_arena_zero[..k]);
        left -= k;
    }
    return off;
}

// Gives back the chunk at `off` whose capacity is `cap`.
fn detail_arena_release(off: i64, cap: i64) {
    if off < 0 { return; }
    let c = detail_arena_class(cap);
    detail_arena_used -= cap;
    detail_arena_put64(off, detail_arena_free[c]);
    detail_arena_free[c] = off;
}
