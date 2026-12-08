namespace aukio;
import .clock;

// Stops the program with `message` when `ok` is false.
fn detail_require(ok: bool, message: const u8[:]) {
    if !ok {
        print(message);
        assert(false);
    }
}

// What the scheduler learned during one pass over every task kind.
struct detail_Pass { ran: i64 = 0, live: i64 = 0, next_deadline: i64 = 9223372036854775807 }
var detail_pass: detail_Pass = detail_Pass { .. };

// Pushes `frame` into `arr` when the array holds tasks of that kind, and returns its index, or -1 for any other kind.
fn detail_put<U, T>(arr: Cell<U>[>..]&, frame: T, detached: bool) -> i64 {
    const if same<U, T> {
        arr.push(Cell<U> { frame: frame, state: 0, deadline: NO_DEADLINE, detached: detached });
        return arr.len - 1;
    } else {
        return -1;
    }
}

// Starts a task. `tasks` is the application's root struct with one `Cell<kind>[>..]` array per coroutine kind;
// the compiler picks the array whose element is the frame's type.
fn spawn<TT, T>(tasks: TT&, frame: T) -> Handle<T> {
    var index = -1;
    const for <N, A> in fields<TT> {
        if index < 0 { index = detail_put(tasks.A, frame, false); }
    }
    detail_require(index >= 0, "aukio::spawn: the task table has no array for this coroutine");
    return Handle<T> { index as u32, 0 };
}

// Starts a task whose result nobody collects.
fn spawn_detached<TT, T>(tasks: TT&, frame: T) {
    var index = -1;
    const for <N, A> in fields<TT> {
        if index < 0 { index = detail_put(tasks.A, frame, true); }
    }
    detail_require(index >= 0, "aukio::spawn_detached: the task table has no array for this coroutine");
}

// Returns the result of a finished task. Pass the task kind's own array so Goose can infer the result type.
fn take_result<T>(arr: Cell<T>[>..]&, handle: Handle<T>) {
    let cell .= arr[handle.index as i64];
    detail_require(cell.state == 2, "aukio::take_result: the task has not finished");
    cell.state = 3;
    return result(cell.frame);
}

// Writes a finished task's result into `out`, for callers that hold the whole task table.
fn take_result_into<TT, T, R>(tasks: TT&, handle: Handle<T>, out: R&) {
    const for <N, A> in fields<TT> { detail_take_into(tasks.A, handle, out); }
}

fn detail_take_into<U, T, R>(arr: Cell<U>[>..]&, handle: Handle<T>, out: R&) {
    const if same<U, T> {
        let cell .= arr[handle.index as i64];
        detail_require(cell.state == 2, "aukio::take_result_into: the task has not finished");
        cell.state = 3;
        out = result(cell.frame);
    }
}

// Resumes every task of one kind that is new or whose deadline has passed.
fn detail_step_kind<T>(arr: Cell<T>[>..]&) {
    for i in arr.len {
        let c .= arr[i];
        if c.state == 0 || (c.state == 1 && c.deadline <= detail_now_ns) {
            let ev = if c.state == 0 { Event.Start } else { Event.Timeout };
            let w, more = resume(c.frame, ev);
            detail_pass.ran += 1;
            if more { c.state = 1; c.deadline = w.deadline; } else { c.state = 2; }
        }
        if c.state == 1 {
            detail_pass.live += 1;
            if c.deadline < detail_pass.next_deadline { detail_pass.next_deadline = c.deadline; }
        }
    }
}

fn detail_step_all<TT>(tasks: TT&) {
    detail_pass = detail_Pass { .. };
    const for <N, A> in fields<TT> { detail_step_kind(tasks.A); }
}

// Runs every task until none is left, moving the simulated clock to each deadline in turn.
fn run<TT>(tasks: TT&) {
    loop {
        detail_step_all(tasks);
        if detail_pass.live == 0 { return; }
        if detail_pass.ran == 0 {
            detail_require(detail_pass.next_deadline != NO_DEADLINE, "aukio::run: every task waits forever");
            detail_now_ns = detail_pass.next_deadline;
        }
    }
}

// Runs what is ready and fires what is due, for at most `budget_ns` of runtime clock, then returns the number of
// tasks still alive. A negative budget counts as zero. This is the call a game or UI loop makes once per frame.
fn poll_once<TT>(tasks: TT&, budget_ns: i64) -> i64 {
    var allowed = budget_ns;
    if allowed < 0 { allowed = 0; }
    let limit = detail_now_ns + allowed;
    var passes = 0;
    loop {
        detail_step_all(tasks);
        passes += 1;
        if detail_pass.live == 0 { return 0; }
        if detail_pass.ran > 0 {
            if passes >= 128 { return detail_pass.live; }
        } else if detail_pass.next_deadline <= limit {
            detail_now_ns = detail_pass.next_deadline;
        } else {
            detail_now_ns = limit;
            return detail_pass.live;
        }
    }
}
