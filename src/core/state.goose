namespace aukio;
import src.types.types;
import src.time.clock;
import src.time.wheel;

// The runtime's own state: everything that does not depend on the application's task table. One thread owns it all.
// Tasks are named by a 64-bit token, `kind (8 bits) | slot (24 bits) | generation (32 bits)`. The bookkeeping of
// every task sits in one table of heads, indexed by slot, so waking, killing and unregistering never need the
// application's task table; only resuming a frame does.

// Stops the program with `message` when `ok` is false.
fn detail_require(ok: bool, message: const u8[:]) {
    if !ok {
        print(message);
        assert(false);
    }
}

// Task states.
let detail_FREE:    u8 = 0;
let detail_READY:   u8 = 1;
let detail_RUNNING: u8 = 2;
let detail_WAITING: u8 = 3;
let detail_DONE:    u8 = 4;

// Task flags.
let detail_F_DETACHED:  u8 = 1;
let detail_F_CANCEL:    u8 = 2;
let detail_F_DELIVERED: u8 = 4;
let detail_F_KILL:      u8 = 8;

// Registration kinds: what a waiting task is entered in.
let detail_R_TIMER:  u8 = 1;
let detail_R_WAIT:   u8 = 2;
let detail_R_READER: u8 = 3;
let detail_R_WRITER: u8 = 4;

// Readiness bits of a source.
let detail_READABLE:     u8 = 1;
let detail_WRITABLE:     u8 = 2;
let detail_READ_CLOSED:  u8 = 4;
let detail_WRITE_CLOSED: u8 = 8;
let detail_FAILED:       u8 = 16;
// Not a readiness but a note kept with the bits: a stream that starts out marked readable as a guess, before any read.
let detail_GUESS: u8 = 64;

// One registration of a waiting task. `slot` is the timer entry, wait entry or source it is entered in.
struct detail_Reg { kind: u8 = 0, slot: u32 = 0 }

struct detail_Head {
    generation: u32 = 1,
    kind:       u8  = 0,
    state:      u8  = 0,
    flags:      u8  = 0,
    // The index of the task's cell in its kind's array.
    cell: u32 = 0,
    // The one event the next resume delivers.
    pending: Event = Event.Start,
    // The wait list whose wake-one made the task ready, or -1: a kill or cancel passes that wake on.
    woken_by:  i32 = -1,
    next_free: i32 = -1,
    // This task's joiner list, or -1.
    joiners: i32 = -1,
    // The timer that kills the task when its cancel grace period ends, or -1.
    grace: i32             = -1,
    regs:  detail_Reg[..9] = [],
}

var detail_heads:          detail_Head[>..] = [];
var detail_head_free:      i32              = -1;
var detail_head_free_tail: i32              = -1;
// Tasks that are not finished: ready, running or waiting.
var detail_live:    i64 = 0;
var detail_spawned: i64 = 0;

// The run queue. Tokens woken during a turn sit behind the turn's end marker and run on the next turn.
var detail_ready:      u64[>..<] = [];
var detail_ready_head: i64       = 0;

// Free cell indices per task kind, first in, first out, so that a cell is reused as late as possible.
struct detail_FreeCell { cell: u32 = 0, next: i32 = -1 }
var detail_free_cells:      detail_FreeCell[>..] = [];
var detail_free_cell_nodes: i32                  = -1;
var detail_cell_free_head:  i32[256]             = [-1; 256];
var detail_cell_free_tail:  i32[256]             = [-1; 256];

// Wait lists. A list id of 0 means "no list yet"; ids start at 1.
// `sticky` lists keep one `permit` when a forwarded wake finds nobody waiting (a Notify).
struct detail_List { head: i32 = -1, tail: i32 = -1, len: i32 = 0, used: bool = false, sticky: bool = false, permit: bool = false }
struct detail_Entry { token: u64 = 0, prev: i32 = -1, next: i32 = -1, list: i32 = -1, index: u8 = 0 }
var detail_lists:       detail_List[>..]  = [];
var detail_list_free:   i32               = -1;
var detail_entries:     detail_Entry[>..] = [];
var detail_entry_free:  i32               = -1;
var detail_entry_count: i64               = 0;
var detail_list_count:  i64               = 0;

// The per-resume operation budget.
var detail_budget_limit: i64 = 128;
var detail_budget:       i64 = 128;
// The token of the task being resumed, or 0 outside a resume.
var detail_cur_token: u64 = 0;

fn detail_make_token(kind: i64, slot: i64, generation: u32) -> u64 {
    return ((kind as u64) << 56) | ((slot as u64) << 32) | (generation);
}
fn detail_token_kind(token: u64) -> i64 { return (token >> 56) as i64; }
fn detail_token_slot(token: u64) -> i64 { return ((token >> 32) & 16777215) as i64; }
fn detail_token_generation(token: u64) -> u32 { return (token & 4294967295) as! u32; }

// True when `token` names a task that has not been freed.
fn detail_token_live(token: u64) -> bool {
    let slot = detail_token_slot(token);
    if slot >= detail_heads.len { return false; }
    let h .= detail_heads[slot];
    return h.generation == detail_token_generation(token) && h.state != detail_FREE;
}

// ---- reset ----

fn detail_state_reset() {
    detail_heads.clear();
    detail_head_free = -1;
    detail_head_free_tail = -1;
    detail_live = 0;
    detail_spawned = 0;
    detail_ready.clear();
    detail_ready_head = 0;
    detail_free_cells.clear();
    detail_free_cell_nodes = -1;
    for i in 256 { detail_cell_free_head[i] = -1; detail_cell_free_tail[i] = -1; }
    detail_lists.clear();
    detail_lists.push(detail_List {});
    detail_list_free = -1;
    detail_entries.clear();
    detail_entry_free = -1;
    detail_entry_count = 0;
    detail_list_count = 0;
    detail_budget = detail_budget_limit;
    detail_cur_token = 0;
    detail_wheel_reset();
}

// ---- wait lists ----

// Allocates a wait list and returns its id (at least 1).
fn detail_list_new() -> i32 {
    if detail_lists.len == 0 { detail_lists.push(detail_List {}); }
    var id = detail_list_free;
    if id >= 0 {
        detail_list_free = detail_lists[id as i64].head;
    } else {
        detail_lists.push(detail_List {});
        id = (detail_lists.len - 1) as i32;
    }
    let l .= detail_lists[id as i64];
    l.head = -1;
    l.tail = -1;
    l.len = 0;
    l.used = true;
    l.sticky = false;
    l.permit = false;
    detail_list_count += 1;
    return id;
}

// Frees an empty wait list.
fn detail_list_release(id: i32) {
    let l .= detail_lists[id as i64];
    detail_require(l.used && l.len == 0, "aukio: a wait list was freed while tasks waited on it");
    l.used = false;
    l.head = detail_list_free;
    detail_list_free = id;
    detail_list_count -= 1;
}

// Enters `token` at the back of a wait list for its interest number `index`, and returns the entry.
fn detail_list_push(id: i32, token: u64, index: u8) -> i32 {
    detail_require(id > 0 && id < detail_lists.len && detail_lists[id as i64].used, "aukio: a wait list was used before it was created");
    var e = detail_entry_free;
    if e >= 0 {
        detail_entry_free = detail_entries[e as i64].next;
    } else {
        detail_entries.push(detail_Entry {});
        e = (detail_entries.len - 1) as i32;
    }
    let l .= detail_lists[id as i64];
    let en .= detail_entries[e as i64];
    en.token = token;
    en.index = index;
    en.list = id;
    en.next = -1;
    en.prev = l.tail;
    if l.tail >= 0 { detail_entries[l.tail as i64].next = e; } else { l.head = e; }
    l.tail = e;
    l.len += 1;
    detail_entry_count += 1;
    return e;
}

// Takes an entry out of its list and frees it.
fn detail_entry_unlink(e: i32) {
    let en .= detail_entries[e as i64];
    detail_require(en.list >= 0, "aukio: a wait entry was removed twice");
    let l .= detail_lists[en.list as i64];
    if en.prev >= 0 { detail_entries[en.prev as i64].next = en.next; } else { l.head = en.next; }
    if en.next >= 0 { detail_entries[en.next as i64].prev = en.prev; } else { l.tail = en.prev; }
    l.len -= 1;
    en.list = -1;
    en.token = 0;
    en.prev = -1;
    en.next = detail_entry_free;
    detail_entry_free = e;
    detail_entry_count -= 1;
}

fn detail_list_len(id: i32) -> i64 {
    if id <= 0 { return 0; }
    return detail_lists[id as i64].len;
}

// ---- registrations ----

// Removes one registration from a task's record without touching the structure it names.
fn detail_reg_drop(slot: i64, kind: u8, target: i64) {
    let h .= detail_heads[slot];
    for i in h.regs.len {
        if h.regs[i].kind == kind && h.regs[i].slot == target {
            h.regs[i] = h.regs[h.regs.len - 1];
            h.regs.pop();
            return;
        }
    }
    detail_require(false, "aukio: a registration was missing from its task");
}

// Removes every registration of a task: eager removal, so nothing a task registered survives its wakeup.
fn detail_unregister(slot: i64) {
    let h .= detail_heads[slot];
    for i in h.regs.len {
        let r = h.regs[i];
        if r.kind == detail_R_TIMER { detail_timer_remove(r.slot as i32); }
        else if r.kind == detail_R_WAIT { detail_entry_unlink(r.slot as i32); }
        else { detail_source_clear(r.slot, r.kind == detail_R_READER); }
    }
    h.regs.clear();
}

// ---- waking ----

// The single wake rule. Makes a waiting task ready with `event`; returns false, and does nothing, when the task is
// gone or is not waiting (it was already woken this turn, is running, or has finished).
fn detail_wake(token: u64, event: Event, via_list: i32) -> bool {
    let slot = detail_token_slot(token);
    if slot >= detail_heads.len { return false; }
    let h .= detail_heads[slot];
    if h.generation != detail_token_generation(token) || h.state != detail_WAITING { return false; }
    detail_unregister(slot);
    h.state = detail_READY;
    h.pending = event;
    h.woken_by = via_list;
    detail_ready.push(token);
    return true;
}

// Wakes the first waiter of a list with its own interest number. Returns false when nobody waits.
fn detail_list_wake_one(id: i32) -> bool {
    if id <= 0 { return false; }
    let l .= detail_lists[id as i64];
    if l.head < 0 { return false; }
    let e = l.head;
    let token = detail_entries[e as i64].token;
    let index = detail_entries[e as i64].index;
    detail_entry_unlink(e);
    detail_reg_drop(detail_token_slot(token), detail_R_WAIT, e);
    let woke = detail_wake(token, Event.Ready { index, 0 }, id);
    detail_require(woke, "aukio: a wait list held a task that was not waiting");
    return true;
}

// Wakes every waiter of a list, in order, and returns how many.
fn detail_list_wake_all(id: i32) -> i64 {
    var n = 0;
    while detail_list_wake_one(id) { n += 1; }
    return n;
}

// Passes a wake-one on when the task it woke is killed or cancelled before it runs.
fn detail_forward_wake(h: detail_Head&) {
    if h.woken_by >= 0 {
        let list = h.woken_by;
        h.woken_by = -1;
        if !detail_list_wake_one(list) && detail_lists[list as i64].sticky { detail_lists[list as i64].permit = true; }
    }
}

// ---- heads and cells ----

// Allocates the bookkeeping of a new task of `kind` whose frame is cell `cell`, ready to start.
fn detail_head_alloc(kind: i64, cell: i64) -> u64 {
    var slot = detail_head_free;
    if slot >= 0 {
        detail_head_free = detail_heads[slot].next_free;
        if detail_head_free < 0 { detail_head_free_tail = -1; }
    } else {
        detail_heads.push(detail_Head {});
        slot = (detail_heads.len - 1) as i32;
        detail_require(slot < 16777216, "aukio: more than 16 million tasks");
    }
    let h .= detail_heads[slot];
    h.kind = kind as u8;
    h.state = detail_READY;
    h.flags = 0;
    h.cell = cell as u32;
    h.pending = Event.Start;
    h.woken_by = -1;
    h.next_free = -1;
    h.joiners = -1;
    h.grace = -1;
    h.regs.clear();
    detail_live += 1;
    detail_spawned += 1;
    let token = detail_make_token(kind, slot, h.generation);
    detail_ready.push(token);
    return token;
}

// Takes a cell index of a kind from its free list, or -1.
fn detail_cell_take(kind: i64) -> i64 {
    let n = detail_cell_free_head[kind];
    if n < 0 { return -1; }
    let cell = detail_free_cells[n as i64].cell as i64;
    detail_cell_free_head[kind] = detail_free_cells[n as i64].next;
    if detail_cell_free_head[kind] < 0 { detail_cell_free_tail[kind] = -1; }
    detail_free_cells[n as i64].next = detail_free_cell_nodes;
    detail_free_cell_nodes = n;
    return cell;
}

fn detail_cell_give(kind: i64, cell: i64) {
    var n = detail_free_cell_nodes;
    if n >= 0 {
        detail_free_cell_nodes = detail_free_cells[n as i64].next;
    } else {
        detail_free_cells.push(detail_FreeCell {});
        n = (detail_free_cells.len - 1) as i32;
    }
    detail_free_cells[n as i64].cell = cell as u32;
    detail_free_cells[n as i64].next = -1;
    if detail_cell_free_tail[kind] >= 0 { detail_free_cells[detail_cell_free_tail[kind] as i64].next = n; } else { detail_cell_free_head[kind] = n; }
    detail_cell_free_tail[kind] = n;
}

// Wakes every joiner of a task with `readiness` (0: it finished, 1: it was killed) and frees the joiner list.
fn detail_wake_joiners(h: detail_Head&, readiness: u8) {
    if h.joiners < 0 { return; }
    let list = h.joiners;
    h.joiners = -1;
    while detail_lists[list as i64].head >= 0 {
        let e = detail_lists[list as i64].head;
        let token = detail_entries[e as i64].token;
        let index = detail_entries[e as i64].index;
        detail_entry_unlink(e);
        detail_reg_drop(detail_token_slot(token), detail_R_WAIT, e);
        detail_wake(token, Event.Ready { index, readiness }, -1);
    }
    detail_list_release(list);
}

fn detail_grace_clear(h: detail_Head&) {
    if h.grace >= 0 {
        detail_timer_remove(h.grace);
        h.grace = -1;
    }
}

// Frees a task's slot and cell. A task that had not finished is killed: its registrations go, its joiners are told,
// and a wake-one it was woken by is passed on.
fn detail_free_task(slot: i64) {
    let h .= detail_heads[slot];
    detail_require(h.state != detail_FREE && h.state != detail_RUNNING, "aukio: a task was freed twice or while running");
    if h.state != detail_DONE {
        detail_unregister(slot);
        detail_forward_wake(h);
        detail_live -= 1;
        detail_wake_joiners(h, 1);
    }
    detail_grace_clear(h);
    if h.joiners >= 0 { detail_wake_joiners(h, 0); }
    detail_cell_give(h.kind, h.cell);
    h.state = detail_FREE;
    h.generation += 1;
    if h.generation == 0 { h.generation = 1; }
    h.next_free = -1;
    if detail_head_free_tail >= 0 { detail_heads[detail_head_free_tail as i64].next_free = slot as i32; } else { detail_head_free = slot as i32; }
    detail_head_free_tail = slot as i32;
}

// ---- cancellation and kill (untyped) ----

fn detail_arm_grace(token: u64, grace_ms: i64) {
    let h .= detail_heads[detail_token_slot(token)];
    detail_grace_clear(h);
    detail_clock_refresh();
    if grace_ms > 0 { h.grace = detail_timer_add(detail_now_ns + grace_ms * 1000000, token, detail_TIMER_GRACE); }
}

fn detail_cancel(token: u64, grace_ms: i64) {
    guard detail_token_live(token) else { return; }
    let slot = detail_token_slot(token);
    let h .= detail_heads[slot];
    guard h.state != detail_DONE else { return; }
    if h.flags & (detail_F_CANCEL | detail_F_DELIVERED) == 0 {
        h.flags = h.flags | detail_F_CANCEL;
        if h.state == detail_WAITING {
            detail_wake(token, Event.Cancel, -1);
        } else if h.state == detail_READY {
            let started = match h.pending { Start => false, _ => true };
            if started {
                detail_forward_wake(h);
                h.pending = Event.Cancel;
            }
        }
    }
    detail_arm_grace(token, grace_ms);
}

fn detail_kill(token: u64) {
    guard detail_token_live(token) else { return; }
    let slot = detail_token_slot(token);
    let h .= detail_heads[slot];
    if h.state == detail_RUNNING {
        h.flags = h.flags | detail_F_KILL;
    } else {
        detail_free_task(slot);
    }
}

// True when a cancel was requested and has not been delivered yet; marks it delivered. Leaves call this on entry.
fn detail_take_cancel() -> bool {
    if detail_cur_token == 0 { return false; }
    let h .= detail_heads[detail_token_slot(detail_cur_token)];
    if h.flags & detail_F_CANCEL != 0 && h.flags & detail_F_DELIVERED == 0 {
        h.flags = h.flags | detail_F_DELIVERED;
        return true;
    }
    return false;
}

// ---- timers firing ----

fn detail_timer_fired(kind: u8, token: u64, entry: i32) {
    if kind == detail_TIMER_WAKE {
        guard detail_token_live(token) else { return; }
        // Drop the fired timer's own registration before waking, so the wake does not remove it twice.
        detail_reg_drop(detail_token_slot(token), detail_R_TIMER, entry);
        detail_wake(token, Event.Timeout, -1);
    } else if kind == detail_TIMER_SIM_CHILD {
        detail_sim_child_timer(token);
    } else {
        guard detail_token_live(token) else { return; }
        let h .= detail_heads[detail_token_slot(token)];
        h.grace = -1;
        detail_kill(token);
    }
}
