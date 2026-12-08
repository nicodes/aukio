namespace aukio;
import src.types.types;
import src.time.clock;
import src.time.wheel;
import src.core.state;
import src.io.source;

// The readiness a task finds when it starts to wait on source `si`: the cached bits of a simulated pipe; for an
// operating-system source none, since it is level triggered and armed only while a task waits, except for a
// descriptor the operating system cannot poll (a regular file), which is always ready.
fn detail_source_bits(si: i64, reading: bool) -> u8 {
    let s .= detail_sources[si];
    if s.kind == detail_SOURCE_PIPE { return s.ready; }
    if s.always { return if reading { detail_READABLE } else { detail_WRITABLE }; }
    return 0;
}

// Enters a task that just yielded `w` in everything it waits for, and sets its state: waiting, or ready at once
// when an interest is already satisfied. `Interest.Now` makes it ready for a later turn.
fn detail_register(token: u64, w: Waits) {
    let slot = detail_token_slot(token);
    {
        let h .= detail_heads[slot];
        h.state = detail_WAITING;
    }
    var immediate = false;
    var imm_event = Event.Timeout;
    var i = 0;
    while i < w.items.len && !immediate {
        let n = i as u8;
        match w.items[i] {
            Now => {
                immediate = true;
                imm_event = Event.Ready { n, 0 };
            },
            List l => {
                let e = detail_list_push(l.list as i32, token, n);
                detail_heads[slot].regs.push(detail_Reg { detail_R_WAIT, e as u32 });
            },
            Task t => {
                let target = detail_token_slot(t.token);
                detail_require(target != slot, "aukio: a task joined itself");
                if !detail_token_live(t.token) {
                    immediate = true;
                    imm_event = Event.Ready { n, 1 };
                } else if detail_heads[target].state == detail_DONE {
                    immediate = true;
                    imm_event = Event.Ready { n, 0 };
                } else {
                    if detail_heads[target].joiners < 0 { detail_heads[target].joiners = detail_list_new(); }
                    let e = detail_list_push(detail_heads[target].joiners, token, n);
                    detail_heads[slot].regs.push(detail_Reg { detail_R_WAIT, e as u32 });
                }
            },
            Readable r => {
                let si = detail_source_check(r.source);
                let bits = detail_source_bits(si, true);
                if bits & (detail_READABLE | detail_READ_CLOSED | detail_FAILED) != 0 {
                    immediate = true;
                    imm_event = Event.Ready { n, bits };
                } else {
                    detail_require(!detail_sources[si].has_reader, "aukio: a second task waits to read the same source");
                    detail_sources[si].has_reader = true;
                    detail_sources[si].reader = token;
                    detail_sources[si].reader_index = n;
                    detail_heads[slot].regs.push(detail_Reg { detail_R_READER, si as u32 });
                    if detail_sources[si].kind != detail_SOURCE_PIPE { detail_os_arm(si, true); }
                }
            },
            Writable r => {
                let si = detail_source_check(r.source);
                let bits = detail_source_bits(si, false);
                if bits & (detail_WRITABLE | detail_WRITE_CLOSED | detail_FAILED) != 0 {
                    immediate = true;
                    imm_event = Event.Ready { n, bits };
                } else {
                    detail_require(!detail_sources[si].has_writer, "aukio: a second task waits to write the same source");
                    detail_sources[si].has_writer = true;
                    detail_sources[si].writer = token;
                    detail_sources[si].writer_index = n;
                    detail_heads[slot].regs.push(detail_Reg { detail_R_WRITER, si as u32 });
                    if detail_sources[si].kind != detail_SOURCE_PIPE { detail_os_arm(si, false); }
                }
            },
        }
        i += 1;
    }
    if !immediate && w.deadline != NO_DEADLINE {
        if w.deadline <= detail_now_ns {
            immediate = true;
            imm_event = Event.Timeout;
        } else {
            let t = detail_timer_add(w.deadline, token, detail_TIMER_WAKE);
            detail_heads[slot].regs.push(detail_Reg { detail_R_TIMER, t as u32 });
        }
    }
    if immediate { detail_wake(token, imm_event, -1); }
}
