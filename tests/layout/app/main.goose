// The application. tools/run_tests.py also runs this file with its four imports in every one of the 24 orders.
import aukio from "../../..";
import luxor from "../luxor";
import platform.aukio;
import handlers;

fn main() {
    print(aukio_sys::os());
    tasks.conns.push(aukio::Cell<luxor_conn<Tasks>> { frame: luxor_conn<Tasks> { tasks, 3 }, state: 0, deadline: aukio::NO_DEADLINE, detached: false });
    aukio::run(tasks);
    print("results ", result(tasks.conns[0].frame), " ", result(tasks.get_user[0].frame), " at ", aukio::now() / 1000000);
}
