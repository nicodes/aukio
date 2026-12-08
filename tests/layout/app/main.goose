// The application. tools/run_tests.py also runs this file with its four imports in every one of the 24 orders.
import aukio from "../../..";
import library from "../library";
import platform.aukio;
import handlers;

fn main() {
    print(aukio_sys::os());
    aukio_testing::use_sim(1);
    aukio::spawn(tasks, lib_conn<Tasks> { tasks, 3 });
    aukio::run(tasks);
    print("results ", result(tasks.conns[0].frame), " ", result(tasks.get_user[0].frame), " at ", aukio::now() / 1000000);
}
