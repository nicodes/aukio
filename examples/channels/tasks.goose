// tasks.goose
struct Job { id: i64 }
fn handle(job: Job) { print("job ", job.id); }

var jobs = aukio::channel<Job>(64);                  // bounded; capacity fixed at construction

coro fn producer() yield aukio::Waits resume aukio::Event {
    for i in 1000 { aukio::send(jobs, Job { id: i }); }  // waits when full; T inferred from the value
    aukio::close_channel(jobs);
}

coro fn consumer() yield aukio::Waits resume aukio::Event {
    loop {
        let r = aukio::recv<Job>(jobs);              // waits when empty; the type is explicit (draft 4)
        guard r.ok else { return; }                 // closed and drained
        handle(r.value);
    }
}

root struct Tasks { producers: aukio::Cell<producer>[>..] = [], consumers: aukio::Cell<consumer>[>..] = [] }
var tasks: Tasks = Tasks { .. };
