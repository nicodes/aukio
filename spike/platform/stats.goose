// Shared helpers for the platform probes: jitter statistics.
fn st_sort(a: i64[>..]&) {
    // insertion sort, n is small (~600)
    for i in 1..a.len {
        let key = a[i];
        var j = i - 1;
        while j >= 0 && a[j] > key {
            a[j + 1] = a[j];
            j -= 1;
        }
        a[j + 1] = key;
    }
}

fn st_abs(x: i64) -> i64 { if x < 0 { return 0 - x; } return x; }

// ts: frame timestamps in ns. Reports intervals and deviation from period.
fn st_jitter(label: const u8[:], ts: i64[>..]&, period_ns: i64, tol_ns: i64) {
    var iv: i64[>..] = [];
    for i in 1..ts.len { iv.push(ts[i] - ts[i - 1]); }
    var dev: i64[>..] = [];
    for x in iv { dev.push(st_abs(x - period_ns)); }
    var mean_sum: i64 = 0;
    for x in iv { mean_sum += x; }
    st_sort(iv);
    st_sort(dev);
    let n = iv.len;
    let p50 = iv[n / 2];
    let p99 = iv[(n * 99) / 100];
    let mx = iv[n - 1];
    let mn = iv[0];
    let d50 = dev[n / 2];
    let d90 = dev[(n * 90) / 100];
    let d99 = dev[(n * 99) / 100];
    let dmax = dev[n - 1];
    // drift: total elapsed vs ideal
    let total = ts[ts.len - 1] - ts[0];
    let ideal = period_ns * (ts.len - 1);
    print("JITTER ", label, ": frames=", n, " interval_us min/p50/p99/max=", mn / 1000, "/", p50 / 1000, "/", p99 / 1000, "/", mx / 1000,
          " |dev| p50/p90/p99=", d50 / 1000, "/", d90 / 1000, "/", d99 / 1000, "us max=", dmax / 1000, "us mean_us=", mean_sum / n / 1000, " total_drift_us=", (total - ideal) / 1000);
    let ok = d99 <= tol_ns;
    print(if ok { "PASS" } else { "FAIL" }, " jitter p99 deviation within ", tol_ns / 1000, "us: ", label);
}
