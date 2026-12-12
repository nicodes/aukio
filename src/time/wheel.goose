namespace aukio;
import src.types.types;
import std;

// The timer wheel: six levels of 64 slots at one millisecond per tick, which covers 2^36 ms (about 2.2 years).
// A deadline farther away is clamped to the top level and placed again when its slot is reached. Every entry is in
// a doubly linked slot list, so insertion and removal cost O(1); a 64-bit occupancy mask per level finds the next
// slot with one count of trailing zeros. Exact deadlines are kept in nanoseconds and checked when an entry fires,
// so nothing fires early, and `detail_wheel_next_deadline` scans the earliest slot of each level for the exact
// earliest deadline, so an OS wait can end exactly on it.

let detail_NS_PER_TICK:  i64 = 1000000;
let detail_WHEEL_LEVELS: i64 = 6;
// The farthest tick, from the wheel's own position, that a slot can represent.
let detail_WHEEL_SPAN: i64 = 68719476735;

// What a timer does when it fires.
let detail_TIMER_WAKE:  u8 = 0;
let detail_TIMER_GRACE: u8 = 1;
// A scripted child's output or exit is due (the simulation backend).
let detail_TIMER_SIM_CHILD: u8 = 2;

struct detail_Timer { deadline: i64 = 0, token: u64 = 0, prev: i32 = -1, next: i32 = -1, slot: i32 = -1, kind: u8 = 0 }

var detail_timers:      detail_Timer[>..] = [];
var detail_timer_free:  i32               = -1;
var detail_timer_count: i64               = 0;
var detail_wheel_head:  i32[384]          = [-1; 384];
var detail_wheel_tail:  i32[384]          = [-1; 384];
var detail_wheel_mask:  u64[6]            = [0; 6];
// The tick up to which the wheel has fired; the bucket of this tick is checked again on every advance.
var detail_wheel_elapsed: i64 = 0;
// Counts the entries taken out of a slot list; `detail_wheel_advance` compares it before and after a callback to know
// whether the callback removed anything, so it can keep its place in the slot instead of searching from the head.
var detail_wheel_unlinks: i64 = 0;
// The earliest exact deadline in each slot, kept up to date on insertion. A removal that takes out the slot's earliest
// timer marks the slot dirty and the next query for it scans the slot again. Without this every wait would visit every
// timer in the earliest slot of each level, which can hold most of a large server's timers (N-PERF-1).
var detail_slot_min:   i64[384]  = [9223372036854775807; 384];
var detail_slot_dirty: bool[384] = [false; 384];

fn detail_wheel_reset() {
    detail_timers.clear();
    detail_timer_free = -1;
    detail_timer_count = 0;
    for i in 384 { detail_wheel_head[i] = -1; detail_wheel_tail[i] = -1; }
    for i in 6 { detail_wheel_mask[i] = 0; }
    detail_wheel_elapsed = 0;
    detail_wheel_unlinks = 0;
    for i in 384 { detail_slot_min[i] = NO_DEADLINE; detail_slot_dirty[i] = false; }
}

fn detail_tick_of(deadline: i64) -> i64 {
    if deadline < 0 { return 0; }
    return deadline / detail_NS_PER_TICK;
}

// The level a tick belongs to while the wheel stands at `elapsed`: the highest base-64 digit in which they differ.
fn detail_wheel_level(elapsed: i64, when: i64) -> i64 {
    var masked = ((elapsed ^ when) as u64) | 63;
    let limit = (detail_WHEEL_SPAN as u64);
    if masked > limit { masked = limit; }
    let significant = 63 - clz(masked);
    return significant / 6;
}

fn detail_wheel_place(index: i32, when: i64) {
    let level = detail_wheel_level(detail_wheel_elapsed, when);
    let slot = ((when >> (level * 6)) & 63);
    let at = level * 64 + slot;
    let t .= detail_timers[index as i64];
    t.slot = at as i32;
    t.prev = detail_wheel_tail[at];
    t.next = -1;
    if detail_wheel_tail[at] >= 0 { detail_timers[detail_wheel_tail[at] as i64].next = index; } else { detail_wheel_head[at] = index; }
    detail_wheel_tail[at] = index;
    if t.deadline < detail_slot_min[at] { detail_slot_min[at] = t.deadline; }
    detail_wheel_mask[level] = detail_wheel_mask[level] | ((1 as u64) << slot);
}

fn detail_wheel_unlink(index: i32) {
    let t .= detail_timers[index as i64];
    let at = t.slot as i64;
    if t.prev >= 0 { detail_timers[t.prev as i64].next = t.next; } else { detail_wheel_head[at] = t.next; }
    if t.next >= 0 { detail_timers[t.next as i64].prev = t.prev; } else { detail_wheel_tail[at] = t.prev; }
    if detail_wheel_head[at] < 0 {
        let level = at / 64;
        detail_wheel_mask[level] = detail_wheel_mask[level] & ~((1 as u64) << (at % 64));
    }
    detail_wheel_unlinks += 1;
    if detail_wheel_head[at] < 0 {
        detail_slot_min[at] = NO_DEADLINE;
        detail_slot_dirty[at] = false;
    } else if t.deadline <= detail_slot_min[at] {
        detail_slot_dirty[at] = true;
    }
    t.slot = -1;
    t.prev = -1;
    t.next = -1;
}

// The tick to place a deadline at: never before the wheel's position, never beyond its span.
fn detail_clamp_tick(deadline: i64) -> i64 {
    var when = detail_tick_of(deadline);
    if when < detail_wheel_elapsed { when = detail_wheel_elapsed; }
    if when - detail_wheel_elapsed > detail_WHEEL_SPAN - 1 { when = detail_wheel_elapsed + detail_WHEEL_SPAN - 1; }
    return when;
}

// Arms a timer and returns its entry index.
fn detail_timer_add(deadline: i64, token: u64, kind: u8) -> i32 {
    var index = detail_timer_free;
    if index >= 0 {
        detail_timer_free = detail_timers[index as i64].next;
    } else {
        detail_timers.push(detail_Timer {});
        index = (detail_timers.len - 1) as i32;
    }
    let t .= detail_timers[index as i64];
    t.deadline = deadline;
    t.token = token;
    t.kind = kind;
    detail_timer_count += 1;
    detail_wheel_place(index, detail_clamp_tick(deadline));
    return index;
}

// Disarms a timer and frees its entry.
fn detail_timer_remove(index: i32) {
    let t .= detail_timers[index as i64];
    detail_require(t.slot >= 0, "aukio: a timer was removed twice");
    detail_wheel_unlink(index);
    detail_timer_release(index);
}

fn detail_timer_release(index: i32) {
    let t .= detail_timers[index as i64];
    t.slot = -1;
    t.token = 0;
    t.next = detail_timer_free;
    detail_timer_free = index;
    detail_timer_count -= 1;
}

// The first tick, at or after `elapsed`, at which a slot of `level` is due: the slot's start. -1 when empty.
// Also gives the slot in `detail_slot_out`.
var detail_slot_out: i64 = 0;
fn detail_level_due(level: i64) -> i64 {
    let mask = detail_wheel_mask[level];
    if mask == 0 { return -1; }
    let slot_shift = level * 6;
    let slot_range = 1 << slot_shift;
    let level_range = slot_range << 6;
    let now_slot = (detail_wheel_elapsed >> slot_shift) & 63;
    let rotated = rotr(mask, now_slot);
    let zeros = ctz(rotated);
    let slot = (zeros + now_slot) % 64;
    let base = (detail_wheel_elapsed >> (slot_shift + 6)) << (slot_shift + 6);
    var due = base + slot * slot_range;
    if slot < now_slot { due += level_range; }
    detail_slot_out = slot;
    return due;
}

// The earliest exact deadline of any armed timer, or NO_DEADLINE.
fn detail_wheel_next_deadline() -> i64 {
    var best = NO_DEADLINE;
    for level in 6 {
        if detail_wheel_mask[level] == 0 { continue; }
        detail_level_due(level);
        let at = level * 64 + detail_slot_out;
        if detail_slot_dirty[at] {
            var low = NO_DEADLINE;
            var e = detail_wheel_head[at];
            while e >= 0 {
                let t .= detail_timers[e as i64];
                if t.deadline < low { low = t.deadline; }
                e = t.next;
            }
            detail_slot_min[at] = low;
            detail_slot_dirty[at] = false;
        }
        if detail_slot_min[at] < best { best = detail_slot_min[at]; }
    }
    return best;
}

// Fires every timer whose exact deadline is at or before `now`, cascading higher levels as it goes. Each fired entry
// is removed from the wheel first and then handed to `detail_timer_fired`.
fn detail_wheel_advance(now: i64) {
    let target = detail_tick_of(now);
    loop {
        // The earliest due slot over all levels; on a tie the higher level goes first, so a cascade lands before the
        // slots it feeds are fired.
        var best = -1;
        var best_level = -1;
        var best_slot = 0;
        for level in 6 {
            let due = detail_level_due(level);
            if due < 0 { continue; }
            if best < 0 || due <= best { best = due; best_level = level; best_slot = detail_slot_out; }
        }
        if best < 0 || best > target { break; }
        if best > detail_wheel_elapsed { detail_wheel_elapsed = best; }
        let at = best_level * 64 + best_slot;
        if best_level == 0 {
            // Fire what is due in one pass over the slot; an entry of the current tick whose exact deadline lies later
            // stays. A callback may remove other entries (a killed task takes its timer with it), which the unlink
            // count shows; then the pass restarts from the head, the only place known to be linked.
            var e = detail_wheel_head[at];
            while e >= 0 {
                let t .= detail_timers[e as i64];
                let next = t.next;
                if t.deadline <= now {
                    detail_wheel_unlink(e);
                    let kind = t.kind;
                    let token = t.token;
                    detail_timer_release(e);
                    let seen = detail_wheel_unlinks;
                    detail_timer_fired(kind, token, e);
                    e = if detail_wheel_unlinks == seen { next } else { detail_wheel_head[at] };
                } else if detail_tick_of(t.deadline) > best {
                    // Clamped to the wheel's span earlier: it lies farther away than the wheel could say.
                    detail_wheel_unlink(e);
                    detail_wheel_place(e, detail_clamp_tick(t.deadline));
                    e = next;
                } else {
                    e = next;
                }
            }
            if detail_wheel_head[at] >= 0 { break; }
        } else {
            // Cascade: detach the whole slot and place each entry again at the finer level it belongs to.
            var e = detail_wheel_head[at];
            detail_wheel_head[at] = -1;
            detail_wheel_tail[at] = -1;
            detail_slot_min[at] = NO_DEADLINE;
            detail_slot_dirty[at] = false;
            detail_wheel_mask[best_level] = detail_wheel_mask[best_level] & ~((1 as u64) << best_slot);
            while e >= 0 {
                let next = detail_timers[e as i64].next;
                detail_wheel_place(e, detail_clamp_tick(detail_timers[e as i64].deadline));
                e = next;
            }
        }
    }
    if target > detail_wheel_elapsed { detail_wheel_elapsed = target; }
}
