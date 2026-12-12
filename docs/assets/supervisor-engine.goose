// engine.goose: the child of the supervisor example. Reads lines of whole numbers and answers each with their sum.
import os;

fn main() {
    var text: u8[>..] = [];
    while read_line(text) {
        var sum:   i64 = 0;
        var value: i64 = 0;
        var sign:  i64 = 1;
        for c in text {
            if c == '-' { sign = -1; }
            if c >= '0' && c <= '9' { value = value * 10 + (c - '0'); }
            if c == ' ' {
                sum += sign * value;
                value = 0;
                sign = 1;
            }
        }
        print(sum + sign * value);
        flush_stdout();
        text.resize(0);
    }
}
