namespace aukio;
import src.types.types;
import src.time.clock;
import src.time.wheel;
import src.core.state;
import src.core.register;
import src.io.net;

// Spawning, resuming, results, cancellation, the scheduler loop and the diagnostics. The functions here take the
// application's task table, a root struct with one `Cell<kind>[>..]` array per coroutine type, because resuming a
// frame is the one thing the runtime cannot do without knowing the application's types.

// ---- the task table ----

// The number of task kinds in the application's table.
fn detail_kind_count<TT>(tasks: TT&) -> i64 {
    var n = 0;
    const for <N, A> in fields<TT> { n += 1; }
    return n;
}

var detail_table_hash: u64 = 0;

fn detail_name_hash(name: const u8[:], seed: u64) -> u64 {
    var h = seed;
    for c in name { h = (h ^ (c)) * 1099511628211; }
    return h;
}

// A hash of the task table's field names: two different tables on one thread would share kind numbers.
fn detail_hash_table<TT>(tasks: TT&) -> u64 {
    var h: u64 = 14695981039346656037;
    const for <N, A> in fields<TT> { h = detail_name_hash(N, h); }
    return h;
}

// Checks the application's task table once: at most 256 kinds, and one table type per thread.
fn check<TT>(tasks: TT&) {
    detail_require(detail_kind_count(tasks) <= 256, "aukio: a task table holds at most 256 task kinds");
    let h = detail_hash_table(tasks);
    detail_require(detail_table_hash == 0 || detail_table_hash == h, "aukio: two different task tables were used on one thread");
    detail_table_hash = h;
}

// ---- spawning ----

// Pushes `frame` into `arr` when the array holds tasks of that kind, and returns its cell index, or -1 for any other.
fn detail_put<U, T>(arr: Cell<U>[>..]&, frame: T, kind: i64) -> i64 {
    const if same<U, T> {
        var cell = detail_cell_take(kind);
        if cell >= 0 {
            arr[cell] = Cell<U> { frame: frame };
        } else {
            arr.push(Cell<U> { frame: frame });
            cell = arr.len - 1;
        }
        return cell;
    } else {
        return -1;
    }
}

fn detail_spawn<TT, T>(tasks: TT&, frame: T, detached: bool) -> u64 {
    var cell = -1;
    var kind = -1;
    var k = 0;
    const for <N, A> in fields<TT> {
        if cell < 0 {
            cell = detail_put(tasks.A, frame, k);
            if cell >= 0 { kind = k; }
        }
        k += 1;
    }
    detail_require(cell >= 0, "aukio::spawn: the task table has no array for this coroutine");
    detail_require(k <= 256, "aukio: a task table holds at most 256 task kinds");
    let token = detail_head_alloc(kind, cell);
    if detached { detail_heads[detail_token_slot(token)].flags = detail_F_DETACHED; }
    return token;
}

// Starts a task. `tasks` is the application's root struct with one `Cell<kind>[>..]` array per coroutine kind; the
// compiler picks the array whose element is the frame's type. The new task runs on the next turn.
fn spawn<TT, T>(tasks: TT&, frame: T) -> Handle<T> {
    let token = detail_spawn(tasks, frame, false);
    return Handle<T> { detail_token_slot(token) as u32, detail_token_generation(token) };
}

// Starts a task whose result nobody collects; its slot is freed when it ends.
fn spawn_detached<TT, T>(tasks: TT&, frame: T) {
    detail_spawn(tasks, frame, true);
}

// ---- handles ----

// The slot a handle names; stops the program when the handle is stale (its task was taken, detached or killed).
fn detail_handle_slot(index: u32, generation: u32) -> i64 {
    let slot = index as i64;
    detail_require(slot < detail_heads.len && detail_heads[slot].generation == generation && detail_heads[slot].state != detail_FREE,
                   "aukio: a stale task handle was used");
    return slot;
}

// The untyped token of a task, for `aukio::join_token`, and for waiting on a task of any kind.
fn token_of<T>(h: Handle<T>) -> u64 {
    let slot = detail_handle_slot(h.index, h.generation);
    return detail_make_token(detail_heads[slot].kind as i64, slot, h.generation);
}

// True when the task has finished and its result has not been taken.
fn is_done<T>(h: Handle<T>) -> bool {
    let slot = detail_handle_slot(h.index, h.generation);
    return detail_heads[slot].state == detail_DONE;
}

// True when the task with the untyped `token` (from `token_of`) has finished and its slot is not freed yet. False for a
// task still running and for a token whose task was freed. Lets a caller that spawned a task check it after one yield
// without arming a join and its timeout.
fn token_done(token: u64) -> bool {
    let slot = detail_token_slot(token);
    if slot >= detail_heads.len { return false; }
    return detail_heads[slot].generation == detail_token_generation(token) && detail_heads[slot].state == detail_DONE;
}

// Returns the result of a finished task and frees its slot. Pass the task kind's own array so Goose can infer the
// result type. Stops the program when the task has not finished.
fn take_result<T>(arr: Cell<T>[>..]&, h: Handle<T>) {
    let slot = detail_handle_slot(h.index, h.generation);
    detail_require(detail_heads[slot].state == detail_DONE, "aukio::take_result: the task has not finished");
    let r = result(arr[detail_heads[slot].cell as i64].frame);
    detail_free_task(slot);
    return r;
}

fn detail_take_into<U, T, R>(arr: Cell<U>[>..]&, h: Handle<T>, out: R&) {
    const if same<U, T> {
        let slot = detail_handle_slot(h.index, h.generation);
        detail_require(detail_heads[slot].state == detail_DONE, "aukio::take_result_into: the task has not finished");
        out = result(arr[detail_heads[slot].cell as i64].frame);
        detail_free_task(slot);
    }
}

// Writes a finished task's result into `out`, for callers that hold the whole task table.
fn take_result_into<TT, T, R>(tasks: TT&, h: Handle<T>, out: R&) {
    const for <N, A> in fields<TT> { detail_take_into(tasks.A, h, out); }
}

// Releases a task's slot when it ends, or at once when it already ended. The result is dropped.
fn detach<TT, T>(tasks: TT&, h: Handle<T>) {
    let slot = detail_handle_slot(h.index, h.generation);
    if detail_heads[slot].state == detail_DONE {
        detail_free_task(slot);
    } else {
        detail_heads[slot].flags = detail_heads[slot].flags | detail_F_DETACHED;
    }
}

// ---- cancellation ----

// Asks a task to stop. The task's current wait ends with `Event.Cancel`, delivered once; the leaf that receives it
// returns `Err.Cancelled`. After delivery later leaves run normally, so cleanup that waits works. When the task is
// still alive `grace_ms` milliseconds later it is killed; a grace of 0 never kills.
fn cancel<TT, T>(tasks: TT&, h: Handle<T>, grace_ms: i64) {
    detail_cancel(token_of(h), grace_ms);
}

// Stops a task at once. Its frame is forgotten, its registrations are removed, and its joiners are woken. A task that
// kills itself is freed when its current resume ends.
fn kill<TT, T>(tasks: TT&, h: Handle<T>) {
    detail_kill(token_of(h));
}

// True when the running task was asked to stop, whether or not the request was delivered yet.
fn is_cancelled() -> bool {
    if detail_cur_token == 0 { return false; }
    return detail_heads[detail_token_slot(detail_cur_token)].flags & detail_F_CANCEL != 0;
}

// ---- resuming ----

var detail_out_waits: Waits = Waits {};
// Timer slack in nanoseconds: 0 (the default) ends an idle wait exactly on the earliest deadline.
var detail_timer_slack: i64 = 0;

// Rounds a timer deadline up to the next multiple of the slack, so timers whose deadlines fall in one window wake the
// runtime once. Never earlier than the deadline.
fn detail_slacked(deadline: i64) -> i64 {
    if detail_timer_slack <= 1 || deadline == NO_DEADLINE { return deadline; }
    let rounded = ((deadline + detail_timer_slack - 1) / detail_timer_slack) * detail_timer_slack;
    return if rounded < deadline { deadline } else { rounded };
}

// Lets an idle runtime sleep up to `ns` nanoseconds past a timer's deadline when that lets it wake once for every
// timer inside the window, as Tokio does with its one-millisecond ticks. 0 keeps every wait exact. A timer never fires
// early, and the simulation backend ignores the slack. `wait_until` deadlines are not slackened.
fn set_timer_slack(ns: i64) {
    detail_require(ns >= 0, "aukio::set_timer_slack: the slack cannot be negative");
    detail_timer_slack = ns;
}
var detail_out_more: bool = false;

// Resumes cell `cell` of `arr` in place and leaves what it yielded in the scratch globals.
fn detail_resume_kind<T>(arr: Cell<T>[>..]&, cell: i64, ev: Event) {
    let c .= arr[cell];
    let w, more = resume(c.frame, ev);
    detail_out_more = more;
    if more { detail_out_waits = w; }
}

// Settles a task that finished: its joiners are woken, and the slot is freed when it was detached or killed.
fn detail_finish(slot: i64, free_now: bool) {
    let h .= detail_heads[slot];
    h.state = detail_DONE;
    detail_live -= 1;
    detail_grace_clear(h);
    detail_wake_joiners(h, 0);
    if free_now || h.flags & detail_F_DETACHED != 0 { detail_free_task(slot); }
}

fn detail_step<TT>(tasks: TT&, token: u64) {
    let slot = detail_token_slot(token);
    if slot >= detail_heads.len { return; }
    if detail_heads[slot].generation != detail_token_generation(token) || detail_heads[slot].state != detail_READY { return; }
    let kind = detail_heads[slot].kind as i64;
    let cell = detail_heads[slot].cell as i64;
    let ev = detail_heads[slot].pending;
    detail_heads[slot].state = detail_RUNNING;
    detail_heads[slot].pending = Event.Start;
    detail_heads[slot].woken_by = -1;
    match ev {
        Cancel => { detail_heads[slot].flags = detail_heads[slot].flags | detail_F_DELIVERED; },
        _ => {},
    }
    detail_budget = detail_budget_limit;
    detail_cur_token = token;
    var k = 0;
    const for <N, A> in fields<TT> {
        if k == kind { detail_resume_kind(tasks.A, cell, ev); }
        k += 1;
    }
    detail_cur_token = 0;
    let killed = detail_heads[slot].flags & detail_F_KILL != 0;
    if killed { detail_heads[slot].flags = detail_heads[slot].flags & ~detail_F_KILL; }
    if !detail_out_more {
        detail_finish(slot, killed);
    } else if killed {
        detail_heads[slot].state = detail_READY;
        detail_free_task(slot);
    } else {
        detail_register(token, detail_out_waits);
    }
}

// ---- the scheduler loop ----

// Runs the tokens queued when the turn began, in order. Tokens woken meanwhile run on the next turn. Returns how many
// tasks were resumed.
fn detail_turn<TT>(tasks: TT&) -> i64 {
    // Reading the clock is a call into the vDSO (about a hundred instructions). With no timer armed nothing a task does
    // in this turn can depend on the time, and `aukio::now()` and every sleep read the clock themselves.
    detail_turn_count += 1;
    if detail_timer_count > 0 { detail_clock_refresh(); detail_coarse_turn = detail_turn_count; }
    let end = detail_ready.len;
    var ran = 0;
    while detail_ready_head < end {
        let token = detail_ready[detail_ready_head];
        detail_ready_head += 1;
        detail_step(tasks, token);
        ran += 1;
    }
    let rest = detail_ready.len - detail_ready_head;
    for i in rest { detail_ready[i] = detail_ready[detail_ready_head + i]; }
    detail_ready.pop_n(detail_ready_head);
    detail_ready_head = 0;
    return ran;
}

fn detail_has_ready() -> bool { return detail_ready.len > detail_ready_head; }

// The three steps of a poll, kept apart so a caller can run them separately (the game-loop API may split them):
// 1. `detail_turn` runs the tasks that are ready; 2. `detail_step_timers` fires the timers that are due and makes their
// tasks ready; 3. `detail_step_wait` waits in the operating system, until the deadline or until it reports something,
// and wakes what it reports. None of them decides how long a frame is; that is the caller's.
fn detail_step_timers() {
    detail_clock_refresh();
    detail_wheel_advance(detail_now_ns);
}

fn detail_step_wait(deadline_ns: i64) {
    detail_os_block(deadline_ns);
}

// Runs the tasks on the operating system until none is left: ready tasks run, due timers fire, and when nothing is
// ready the loop waits in the operating system until the earliest timer, or until a source, signal or console the
// tasks wait for reports something.
fn detail_run_real<TT>(tasks: TT&) {
    detail_clock_refresh();
    detail_os_poll_now();
    loop {
        if detail_live == 0 { return; }
        if detail_has_ready() {
            detail_turn(tasks);
            if detail_timer_count > 0 {
                detail_clock_refresh();
                detail_wheel_advance(detail_now_ns);
            }
            detail_turns_since_poll += 1;
            if detail_turns_since_poll >= 61 { detail_os_poll_now(); }
            continue;
        }
        detail_clock_refresh();
        detail_wheel_advance(detail_now_ns);
        if detail_has_ready() { continue; }
        let next = detail_wheel_next_deadline();
        if next == NO_DEADLINE && detail_os_waiting == 0 {
            print("aukio::run: deadlock, every task waits for something that cannot happen");
            dump(tasks);
            assert(false);
        }
        detail_os_block(detail_slacked(next));
    }
}

// Runs every task until none is left. With the simulation backend, and no task ready, the virtual clock jumps to the
// earliest deadline; when nothing can ever run again the program stops with a task dump.
fn run<TT>(tasks: TT&) {
    check(tasks);
    if detail_real { detail_run_real(tasks); return; }
    loop {
        if detail_live == 0 { return; }
        if detail_has_ready() {
            detail_turn(tasks);
            detail_wheel_advance(detail_now_ns);
            continue;
        }
        detail_wheel_advance(detail_now_ns);
        if detail_has_ready() { continue; }
        let next = detail_wheel_next_deadline();
        if next == NO_DEADLINE {
            print("aukio::run: deadlock, every task waits for something that cannot happen");
            dump(tasks);
            assert(false);
        }
        if next > detail_now_ns { detail_now_ns = next; }
        detail_wheel_advance(detail_now_ns);
    }
}

// What `wait_until` found when it returned: how many tasks are alive, and why it returned. `host` is true when input
// arrived (a watched descriptor, the console, a resize or a signal reported something) or a task called `wake_host`;
// `deadline` is true when the deadline passed.
struct Woke { live: i64, host: bool, deadline: bool }

// Makes the `wait_until` in progress, or the next one, return after the turn in which this is called. A task that read
// input for the application's own loop calls it, so the loop can handle the input without waiting for its deadline.
fn wake_host() {
    detail_host_woke = true;
}

// Runs the tasks that are ready, fires due timers and polls the operating system, but never blocks: for a host that
// owns the loop and the wait, such as a game engine's per-frame callback. At most `max_turns` turns run per call, so a
// loop of tasks that wake each other cannot keep the host from its frame. Returns the number of tasks alive.
fn poll<TT>(tasks: TT&, max_turns: i64 = 128) -> i64 {
    check(tasks);
    var turns = 0;
    if detail_real {
        detail_clock_refresh();
        detail_os_poll_now();
    }
    loop {
        if detail_live == 0 { return 0; }
        if detail_has_ready() {
            if turns >= max_turns { return detail_live; }
            detail_turn(tasks);
            if detail_real { detail_step_timers(); } else { detail_wheel_advance(detail_now_ns); }
            turns += 1;
            if detail_real && turns % 61 == 0 { detail_os_poll_now(); }
            continue;
        }
        if detail_real { detail_step_timers(); } else { detail_wheel_advance(detail_now_ns); }
        if !detail_has_ready() { return detail_live; }
    }
}

// Services tasks, timers and the operating system until the absolute `deadline_ns` (a reading of `aukio::now()`), and
// returns early when input arrives or a task calls `wake_host`. Ready tasks run first, so an input task has run, and
// may have called `wake_host`, before this returns. For an application that owns its loop: pace it with absolute
// deadlines, `next += period`, so lateness does not accumulate. A deadline in the past still runs what is ready.
// Nothing in Goose can preempt a task, so this returns no later than the deadline plus the longest single resume. On
// the virtual clock an idle wait advances the clock to the deadline, as a real one would pass the time.
fn wait_until<TT>(tasks: TT&, deadline_ns: i64) -> Woke {
    check(tasks);
    if detail_real {
        detail_clock_refresh();
        detail_os_poll_now();
    }
    var turns = 0;
    loop {
        if detail_has_ready() {
            let before = detail_now_ns;
            detail_turn(tasks);
            if detail_real { detail_step_timers(); } else { detail_wheel_advance(detail_now_ns); }
            turns += 1;
            if detail_host_woke { break; }
            if detail_real {
                if detail_now_ns >= deadline_ns { break; }
                if turns % 61 == 0 { detail_os_poll_now(); }
            } else if turns % 128 == 0 {
                // Work that never waits takes no virtual time: a busy loop costs 100 microseconds per 128 turns, so
                // the deadline is reached.
                detail_now_ns += 100000;
                detail_wheel_advance(detail_now_ns);
                if detail_now_ns >= deadline_ns { break; }
            }
            continue;
        }
        if detail_real { detail_step_timers(); } else { detail_wheel_advance(detail_now_ns); }
        if detail_has_ready() { continue; }
        if detail_host_woke { break; }
        if detail_now_ns >= deadline_ns { break; }
        var target = detail_wheel_next_deadline();
        if detail_real { target = detail_slacked(target); }
        if target > deadline_ns { target = deadline_ns; }
        if detail_real {
            detail_step_wait(target);
        } else {
            if target > detail_now_ns { detail_now_ns = target; }
            detail_wheel_advance(detail_now_ns);
        }
    }
    let host = detail_host_woke;
    detail_host_woke = false;
    return Woke { detail_live, host, !host && detail_now_ns >= deadline_ns };
}

// `shutdown`'s poll: runs what is ready and fires what is due until `budget_ns` of runtime clock have passed (or the
// tasks are gone), without waiting out the budget when no task is left.
fn detail_poll_budget<TT>(tasks: TT&, budget_ns: i64) -> i64 {
    var allowed = budget_ns;
    if allowed < 0 { allowed = 0; }
    if detail_real { detail_clock_refresh(); }
    let limit = detail_now_ns + allowed;
    if detail_live == 0 { return 0; }
    wait_until(tasks, limit);
    detail_host_woke = false;
    return detail_live;
}

// Asks every task to stop, lets them clean up for `deadline_ms` milliseconds of runtime clock, then kills the rest and
// closes the sockets and listeners that are still open. Child processes that are still running then are killed with
// their process group (or job) and reaped, and the parent's ends of their pipes closed; their records stay, so
// `aukio::try_wait` reports how each ended. To stop a child gracefully, do it in the cancel path of the task that
// supervises it (`aukio::stop_child`), within the deadline.
// A task that keeps running after the cancel was delivered is killed at the deadline like any other.
fn shutdown<TT>(tasks: TT&, deadline_ms: i64) {
    check(tasks);
    var slot = 0;
    while slot < detail_heads.len {
        let h .= detail_heads[slot];
        if h.state == detail_READY || h.state == detail_WAITING {
            detail_cancel(detail_make_token(h.kind as i64, slot, h.generation), 0);
        }
        slot += 1;
    }
    detail_clock_refresh();
    let limit = detail_now_ns + deadline_ms * 1000000;
    while detail_live > 0 && detail_now_ns < limit {
        let before = detail_now_ns;
        detail_poll_budget(tasks, limit - detail_now_ns);
        // On the virtual clock, work that never waits takes no time, so a task that ignores the cancel and never
        // waits would never reach the deadline: each busy poll (up to 128 turns) costs 100 microseconds.
        if !detail_real && detail_now_ns == before && detail_has_ready() {
            detail_now_ns += 100000;
            detail_wheel_advance(detail_now_ns);
        }
    }
    slot = 0;
    while slot < detail_heads.len {
        let h .= detail_heads[slot];
        if h.state == detail_READY || h.state == detail_WAITING {
            detail_kill(detail_make_token(h.kind as i64, slot, h.generation));
        }
        slot += 1;
    }
    detail_close_all_sockets();
    detail_proc_stop_all();
}

// The runtime clock reading at which the next timer is due, or `NO_DEADLINE`; the current time when a task is ready.
// An application loop can pass this to `wait_until` as its deadline.
fn next_deadline() -> i64 {
    if detail_has_ready() { return detail_now_ns; }
    return detail_wheel_next_deadline();
}

// Sets how many operations that finish without waiting a task may do per resume before it is moved to the back of
// the run queue. The default is 128.
fn set_budget(n: i64) {
    detail_require(n > 0, "aukio::set_budget: the budget must be positive");
    detail_budget_limit = n;
}

// ---- diagnostics ----

fn detail_state_name(state: u8) -> const u8[:] {
    return match state { 1 => "ready", 2 => "running", 3 => "waiting", 4 => "done", _ => "free" };
}

fn detail_dump_kind(name: const u8[:], kind: i64) {
    for slot in detail_heads.len {
        let h .= detail_heads[slot];
        if h.state == detail_FREE || h.kind != kind { continue; }
        var line: u8[>..] = [];
        format(line, "  ", name, "#", slot, " gen ", h.generation, " ", detail_state_name(h.state));
        if h.state == detail_WAITING {
            format(line, ", waits for");
            if h.regs.len == 0 { format(line, " nothing"); }
            for r in h.regs {
                if r.kind == detail_R_TIMER { format(line, " timer@", detail_timers[r.slot as i64].deadline); }
                else if r.kind == detail_R_WAIT { format(line, " list ", detail_entries[r.slot as i64].list); }
                else if r.kind == detail_R_READER { format(line, " readable source ", r.slot); }
                else { format(line, " writable source ", r.slot); }
            }
        }
        if h.flags & detail_F_CANCEL != 0 { format(line, ", cancel requested"); }
        print(line);
    }
}

// Prints every task: its kind, state and what it waits for. The runtime calls it before stopping on a deadlock.
fn dump<TT>(tasks: TT&) {
    print("aukio: ", detail_live, " live tasks at ", detail_now_ns, " ns");
    var k = 0;
    const for <N, A> in fields<TT> {
        detail_dump_kind(N, k);
        k += 1;
    }
}
