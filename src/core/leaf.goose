namespace aukio;
import src.types.types;
import src.time.clock;
import src.core.state;

// Helpers the coroutines share. They are ordinary functions: a coroutine decides, they compute.

// What a leaf reports for the event that ended its wait.
fn detail_event_err(ev: Event) -> Err {
    return match ev { Cancel => Err.Cancelled, Timeout => Err.TimedOut, _ => Err.Ok };
}

fn detail_is_cancel(ev: Event) -> bool {
    return match ev { Cancel => true, _ => false };
}

// True when the running task has used up its operation budget for this resume.
fn detail_budget_spent() -> bool { return detail_budget <= 0; }

// Counts one operation that finished without waiting against the budget.
fn detail_spend() { detail_budget -= 1; }

// Appends a child's interests to a combinator's own and returns how many were added. A combinator whose children wait
// on more than eight interests together stops the program; deeper selects nest.
fn detail_concat(w: Waits&, child: Waits, who: const u8[:]) -> i64 {
    detail_require(w.items.len + child.items.len <= 8, who);
    for it in child.items { w.items.push(it); }
    return child.items.len;
}

// What a combinator hands one of its children for the event it was resumed with, and whether to resume it at all. The
// child's interests start at `offset` in the combined list and number `count`; its own deadline is `deadline`.
fn detail_child_event(ev: Event, offset: i64, count: i64, deadline: i64) -> Event, bool {
    match ev {
        Ready r => {
            let at = r.index as i64;
            if at >= offset && at < offset + count {
                return Event.Ready { (at - offset) as u8, r.readiness }, true;
            }
        },
        Timeout => {
            if deadline <= detail_now_ns { return Event.Timeout, true; }
        },
        Cancel => { return Event.Cancel, true; },
        Start => {},
    }
    return Event.Timeout, false;
}
