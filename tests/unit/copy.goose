// aukio::copy_bytes copies, handles overlap in both directions and tolerates empty slices.
import aukio from "../..";
import platform.aukio;

fn main() {
    var a: u8[16] = [0; 16];
    for i in 16 { a[i] = i as u8; }
    var b: u8[16] = [0; 16];
    aukio::copy_bytes(b[..], a[..]);
    var ok = true;
    for i in 16 { if b[i] != i as u8 { ok = false; } }
    // overlapping, forward: move bytes 0..8 to 4..12
    aukio::copy_bytes(a[4..12], a[0..8]);
    for i in 8 { if a[4 + i] != i as u8 { ok = false; } }
    // overlapping, backward: move bytes 4..12 to 0..8
    var c: u8[16] = [0; 16];
    for i in 16 { c[i] = i as u8; }
    aukio::copy_bytes(c[0..8], c[4..12]);
    for i in 8 { if c[i] != (4 + i) as u8 { ok = false; } }
    aukio::copy_bytes(b[..], a[0..0]);
    var h: u8[40] = [97; 40];
    h[0] = 120;
    h[17] = 10;
    h[39] = 10;
    if aukio::find_byte(h[..], 0, 120) != 0 || aukio::find_byte(h[..], 1, 10) != 17 || aukio::find_byte(h[..], 18, 10) != 39 { ok = false; }
    if aukio::find_byte(h[..], 18, 120) != -1 || aukio::find_byte(h[..], 40, 10) != -1 || aukio::find_byte(h[0..17], 0, 10) != -1 { ok = false; }
    if aukio::find_byte(h[5..30], 0, 10) != 12 { ok = false; }
    print(if ok { "ok copy_bytes" } else { "FAIL copy_bytes" });
}
