// Windows has no TCP yet: the calls exist and report `Err.Unsupported`, so a program that only runs on Linux and macOS
// fails with a clear error instead of misbehaving. The Linux and macOS test is main.goose.
import aukio from "../..";
import platform.aukio;

fn main() {
    let l = aukio::tcp_listen(aukio::localhost_v4(0));
    print("listen: ", l.err);
    let s = aukio::tcp_socket();
    print("socket: ", s.err);
    let a = aukio::parse_addr("127.0.0.1:80");
    print("parse: ", a.err, " ", a.addr.port);
}
