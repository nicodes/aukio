// An open-loop load generator for echo servers, independent of Aukio and of the server under test.
//
//   loadgen load ADDR CONNS RATE SECS [SIZE] [WARMUP] [THREADS]   send RATE requests per second in all, spread over CONNS
//                                                       connections on a fixed schedule, and print latency percentiles
//   loadgen ping ADDR SECS [SIZE]                       one connection, one request at a time: round-trip times
//   loadgen idle ADDR COUNT PID                         open COUNT idle connections, check they echo, and print the
//                                                       server's resident memory (PID) before and after
//
// Open loop: every request has an intended send time on a fixed schedule, and its latency is measured from that time,
// not from when it was actually written, so a server that falls behind is charged for the delay (no coordinated omission).
use std::net::SocketAddr;
use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpSocket, TcpStream};

fn rss_kib(pid: u32) -> u64 {
    let text = std::fs::read_to_string(format!("/proc/{pid}/status")).unwrap_or_default();
    text.lines()
        .find(|l| l.starts_with("VmRSS:"))
        .and_then(|l| l.split_whitespace().nth(1))
        .and_then(|v| v.parse().ok())
        .unwrap_or(0)
}

fn percentile(sorted: &[u32], p: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    let index = ((sorted.len() as f64 - 1.0) * p).round() as usize;
    sorted[index] as f64
}

async fn connect(addr: SocketAddr, source: Option<std::net::IpAddr>) -> TcpStream {
    loop {
        let socket = TcpSocket::new_v4().unwrap();
        if let Some(ip) = source {
            socket.bind(SocketAddr::new(ip, 0)).unwrap();
        }
        match socket.connect(addr).await {
            Ok(stream) => {
                stream.set_nodelay(true).unwrap();
                return stream;
            }
            Err(_) => tokio::time::sleep(Duration::from_millis(5)).await,
        }
    }
}

// One thread owns a share of the connections and spins: it sends each request at its intended time and reads whatever
// has arrived, so timing is not at the mercy of a timer wheel's resolution. Run it on cores of its own.
fn load_thread(
    addr: SocketAddr,
    first_conn: usize,
    mine: usize,
    conns: usize,
    interval: Duration,
    count: usize,
    start: Instant,
    warmup: Duration,
    size: usize,
) -> Vec<u32> {
    struct Conn {
        stream: std::net::TcpStream,
        first: Instant,
        sent: usize,
        got: usize,
        partial: usize,
    }
    let mut list: Vec<Conn> = Vec::new();
    for i in 0..mine {
        let stream = std::net::TcpStream::connect(addr).expect("connect");
        stream.set_nodelay(true).unwrap();
        stream.set_nonblocking(true).unwrap();
        let global = first_conn + i;
        list.push(Conn { stream, first: start + interval.mul_f64(global as f64 / conns as f64), sent: 0, got: 0, partial: 0 });
    }
    let payload = vec![b'x'; size];
    let mut buf = vec![0u8; 65536];
    let mut latencies: Vec<u32> = Vec::with_capacity(mine * count);
    let mut done = 0;
    use std::io::{Read, Write};
    while done < mine {
        done = 0;
        let now = Instant::now();
        for c in list.iter_mut() {
            while c.sent < count && c.first + interval.mul_f64(c.sent as f64) <= now {
                match c.stream.write(&payload) {
                    Ok(n) if n == size => c.sent += 1,
                    Ok(_) => panic!("partial request write"),
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => break,
                    Err(e) => panic!("write: {e}"),
                }
            }
            loop {
                match c.stream.read(&mut buf) {
                    Ok(0) => panic!("server closed"),
                    Ok(n) => {
                        let at = Instant::now();
                        let total = c.partial + n;
                        let complete = total / size;
                        c.partial = total % size;
                        for _ in 0..complete {
                            let intended = c.first + interval.mul_f64(c.got as f64);
                            if intended >= start + warmup {
                                latencies.push(at.saturating_duration_since(intended).as_micros().min(u32::MAX as u128) as u32);
                            }
                            c.got += 1;
                        }
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => break,
                    Err(e) => panic!("read: {e}"),
                }
            }
            if c.got >= count {
                done += 1;
            }
        }
    }
    latencies
}

fn load(addr: SocketAddr, conns: usize, rate: f64, secs: f64, size: usize, warmup: f64, threads: usize) {
    let total = secs + warmup;
    let per_conn = rate / conns as f64;
    let interval = Duration::from_secs_f64(1.0 / per_conn);
    let count = (per_conn * total) as usize;
    let start = Instant::now() + Duration::from_millis(500);
    let warm = Duration::from_secs_f64(warmup);
    let mut handles = Vec::new();
    let mut first = 0;
    for t in 0..threads {
        let mine = conns / threads + if t < conns % threads { 1 } else { 0 };
        let f = first;
        handles.push(std::thread::spawn(move || load_thread(addr, f, mine, conns, interval, count, start, warm, size)));
        first += mine;
    }
    let mut all: Vec<u32> = Vec::new();
    for h in handles {
        all.extend(h.join().unwrap());
    }
    all.sort_unstable();
    let achieved = all.len() as f64 / secs;
    println!(
        "rate {:>8.0} achieved {:>8.0} n {:>8} p50 {:>7.0}us p90 {:>7.0}us p99 {:>7.0}us p999 {:>7.0}us max {:>7.0}us",
        rate,
        achieved,
        all.len(),
        percentile(&all, 0.5),
        percentile(&all, 0.9),
        percentile(&all, 0.99),
        percentile(&all, 0.999),
        percentile(&all, 1.0)
    );
}

async fn ping(addr: SocketAddr, secs: f64, size: usize) {
    let mut stream = connect(addr, None).await;
    let payload = vec![b'x'; size];
    let mut buf = vec![0u8; size];
    let end = Instant::now() + Duration::from_secs_f64(secs);
    let mut times: Vec<u32> = Vec::new();
    while Instant::now() < end {
        let t = Instant::now();
        stream.write_all(&payload).await.unwrap();
        stream.read_exact(&mut buf).await.unwrap();
        times.push(t.elapsed().as_nanos().min(u32::MAX as u128) as u32);
    }
    times.sort_unstable();
    println!(
        "ping n {:>8} p50 {:>7.1}us p99 {:>7.1}us max {:>7.1}us",
        times.len(),
        percentile(&times, 0.5) / 1000.0,
        percentile(&times, 0.99) / 1000.0,
        percentile(&times, 1.0) / 1000.0
    );
}

async fn idle(addr: SocketAddr, count: usize, pid: u32) {
    let before = rss_kib(pid);
    let mut held = Vec::with_capacity(count);
    for i in 0..count {
        // About 20 000 connections per source address stay clear of the ephemeral port range.
        let source: std::net::IpAddr = format!("127.0.{}.{}", 1 + i / 60000, 1 + (i / 20000) % 3).parse().unwrap();
        held.push(connect(addr, Some(source)).await);
    }
    tokio::time::sleep(Duration::from_millis(500)).await;
    // Every connection must really be served: one echo on a sample of them.
    let mut ok = 0usize;
    let step = (count / 1000).max(1);
    let mut checked = 0usize;
    let mut i = 0;
    while i < held.len() {
        let s = &mut held[i];
        s.write_all(b"ping").await.unwrap();
        let mut buf = [0u8; 4];
        if s.read_exact(&mut buf).await.is_ok() && &buf == b"ping" {
            ok += 1;
        }
        checked += 1;
        i += step;
    }
    tokio::time::sleep(Duration::from_millis(500)).await;
    let after = rss_kib(pid);
    println!(
        "idle {} connections, {} of {} sampled echoed; server RSS {} KiB -> {} KiB, {:.0} bytes per connection",
        count,
        ok,
        checked,
        before,
        after,
        (after.saturating_sub(before)) as f64 * 1024.0 / count as f64
    );
}

// Connects and closes `total` times from `threads` threads (a connection costs the client its handshake, one byte is
// echoed so the server really served it), and reports the connections per second the server accepted.
fn accept(addr: SocketAddr, total: usize, threads: usize) {
    use std::io::{Read, Write};
    let started = Instant::now();
    let per = total / threads;
    let handles: Vec<_> = (0..threads)
        .map(|_| {
            std::thread::spawn(move || {
                for _ in 0..per {
                    let mut s = std::net::TcpStream::connect(addr).expect("connect");
                    s.set_nodelay(true).ok();
                    s.write_all(b"x").unwrap();
                    let mut b = [0u8; 1];
                    s.read_exact(&mut b).unwrap();
                }
            })
        })
        .collect();
    for h in handles {
        h.join().unwrap();
    }
    let took = started.elapsed().as_secs_f64();
    println!("accept n {} threads {} {:.0} conn/s", per * threads, threads, (per * threads) as f64 / took);
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let rt = tokio::runtime::Builder::new_multi_thread().worker_threads(4).enable_all().build().unwrap();
    let addr: SocketAddr = args.get(2).expect("address").parse().expect("address like 127.0.0.1:7878");
    let num = |i: usize, d: f64| args.get(i).and_then(|v| v.parse::<f64>().ok()).unwrap_or(d);
    match args.get(1).map(String::as_str) {
        Some("load") => load(addr, num(3, 64.0) as usize, num(4, 10000.0), num(5, 3.0), num(6, 64.0) as usize, num(7, 1.0), num(8, 4.0) as usize),
        Some("ping") => rt.block_on(ping(addr, num(3, 3.0), num(4, 64.0) as usize)),
        Some("accept") => accept(addr, num(3, 20000.0) as usize, num(4, 4.0) as usize),
        Some("idle") => rt.block_on(idle(addr, num(3, 1000.0) as usize, num(4, 0.0) as u32)),
        _ => eprintln!("usage: loadgen load|ping|idle ADDR ..."),
    }
}
