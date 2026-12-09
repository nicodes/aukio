// Runtime microbenchmarks on Tokio's current-thread runtime, the same shapes as benchmarks/micro (Aukio):
//   tokio-micro spawn|spawn_seq|timers|channel|pingpong|idle N [SPREAD_MS]
// Each prints one line with the cost in nanoseconds per operation.
use std::sync::atomic::{AtomicI64, Ordering::Relaxed};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::{mpsc, Notify};
use tokio::time::{sleep, sleep_until, Instant as TInstant};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let name = args[1].clone();
    let n: i64 = args[2].parse().unwrap();
    let spread_ms: i64 = args.get(3).map(|s| s.parse().unwrap()).unwrap_or(1);
    let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
    rt.block_on(async move {
        match name.as_str() {
            "spawn" => {
                let started = Instant::now();
                let mut done = 0i64;
                let mut sum = 0i64;
                while done < n {
                    let mut hs = Vec::with_capacity(1000);
                    for i in 0..1000i64 { hs.push(tokio::spawn(async move { i + 1 })); }
                    for h in hs { sum += h.await.unwrap(); }
                    done += 1000;
                }
                println!("spawn {} {} ns/op (sum {})", done, started.elapsed().as_nanos() as i64 / done, sum);
            }
            "spawn_seq" => {
                let started = Instant::now();
                let mut sum = 0i64;
                for i in 0..n { sum += tokio::spawn(async move { i + 1 }).await.unwrap(); }
                println!("spawn_seq {} {} ns/op (sum {})", n, started.elapsed().as_nanos() as i64 / n, sum);
            }
            "timers" => {
                let armed = Arc::new(AtomicI64::new(0));
                let fired = Arc::new(AtomicI64::new(0));
                let last = Arc::new(AtomicI64::new(0));
                let lead = Duration::from_nanos((3_000_000_000 + n * 3000) as u64);
                let zero = Instant::now();
                let base = TInstant::now() + lead;
                let os_base = lead.as_nanos() as i64;
                for i in 0..n {
                    let (armed, fired, last) = (armed.clone(), fired.clone(), last.clone());
                    let when = base + Duration::from_nanos((((i * 7919) % n) * (spread_ms * 1_000_000 / n)) as u64);
                    tokio::spawn(async move {
                        armed.fetch_add(1, Relaxed);
                        sleep_until(when).await;
                        fired.fetch_add(1, Relaxed);
                        last.store(zero.elapsed().as_nanos() as i64, Relaxed);
                    });
                }
                while armed.load(Relaxed) < n { tokio::task::yield_now().await; }
                let armed_at = zero.elapsed().as_nanos() as i64;
                while fired.load(Relaxed) < n { sleep(Duration::from_millis(100)).await; }
                println!("timers {} arm {} ns/op, fire {} ns/op", n, armed_at / n, (last.load(Relaxed) - os_base) / n);
            }
            "channel" => {
                let (tx, mut rx) = mpsc::channel::<i64>(64);
                tokio::spawn(async move { for i in 0..n { tx.send(i).await.unwrap(); } });
                let started = Instant::now();
                let mut sum = 0i64;
                while let Some(v) = rx.recv().await { sum += v; }
                println!("channel {} {} ns/msg (sum {})", n, started.elapsed().as_nanos() as i64 / n, sum);
            }
            "pingpong" => {
                let a = Arc::new(Notify::new());
                let b = Arc::new(Notify::new());
                let (a2, b2) = (a.clone(), b.clone());
                tokio::spawn(async move { for _ in 0..n { b2.notified().await; a2.notify_one(); } });
                let started = Instant::now();
                for _ in 0..n { b.notify_one(); a.notified().await; }
                println!("pingpong {} {} ns/round trip", n, started.elapsed().as_nanos() as i64 / n);
            }
            "idle" => {
                let armed = Arc::new(AtomicI64::new(0));
                for _ in 0..n {
                    let armed = armed.clone();
                    tokio::spawn(async move { armed.fetch_add(1, Relaxed); sleep(Duration::from_secs(3600)).await; });
                }
                while armed.load(Relaxed) < n { tokio::task::yield_now().await; }
                println!("idle {} ready", n);
                sleep(Duration::from_secs(4)).await;
            }
            _ => println!("unknown benchmark"),
        }
    });
}
