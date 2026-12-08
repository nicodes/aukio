// Checks that the generated platform file selects the backend of the operating system the test runs on, and
// that the backend's extern binding reaches the operating system library. The expected name is the first argument.
import aukio from "../..";
import platform.aukio;
import os;

fn main() {
    let values = args();
    assert(values.len == 2);
    assert(aukio_sys::os() == values[1]);
    assert(aukio_sys::process_id() > 0);
    print("platform ", aukio_sys::os(), " ok");
}
