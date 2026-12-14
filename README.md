<!-- Generated from private documentation source. Do not edit directly. Source SHA256: 697b097c0949f5cc2c3e718293c739c4ff8bdacb205d83f7500a965cacb45783 -->

# Aukio

Aukio is an async runtime for Goose. Tasks are Goose coroutines that wait with ordinary calls, such as `aukio::sleep(100)`. A task table that the application declares holds the coroutine frames, and `aukio::run` drives them.

Aukio is early. It waits on the real operating system on Linux, macOS and Windows: timers with exact deadlines (the timer wheel sits on an epoll or kqueue wait, or on a high-resolution timer on Windows), terminal input readiness, window resizes, signals and child processes, in `aukio::run` for servers and in `aukio::wait_until`, which paces an application's own loop by absolute deadlines and returns early on input. A 60 Hz loop keeps its frame interval within 1 ms at the 99th percentile on Linux and Windows in CI. Beside that sit a scheduler and task table, cancellation with a grace period, select and join, channels and sync primitives, and a deterministic backend with in-memory streams and fault injection (`aukio_testing::use_sim(seed)`), so the same seed repeats a run exactly. TCP works on Linux and macOS: `aukio::tcp_listen` and `aukio::accept` serve, `aukio::tcp_socket` and `aukio::connect` connect, and `aukio::read` and `aukio::write_all` move bytes into buffers the application owns, on epoll and kqueue, with the same API on the simulation backend (including injected failures). An idle connection costs 127 bytes of runtime memory beside the application's own buffer. On Windows the socket calls report `Err.Unsupported` for now. Child processes work the same way on all three systems: `aukio::spawn_process` starts a program with piped standard streams and extra pipes on chosen descriptors, `aukio::read_line`, `aukio::read_until` and `aukio::write_pipe_all` talk to it without blocking other tasks, and `aukio::stop_child` ends it and everything it started; scripted children run the same API on the simulation backend. For private working folders, blocking calls never follow a link: `aukio::path_kind` says what is at a path, `aukio::path_owner` says whether it is the caller's own or the system's and whether anyone else may write to it (from the mode and access lists, inheritable entries included, or `Unknown` where the file system makes owners up), and whether a shared folder is sticky, `aukio::read_link` reads one link without following it, `aukio::open_folder` and `aukio::read_folder` list a folder one bounded read of at most 4 KiB at a time, `aukio::create_private_dir` creates one folder only its owner can use, `aukio::remove_tree` removes a tree relative to open folder handles without entering a mount point, within entry and depth limits that also bound its time and memory, and `aukio::try_lock_file` and `aukio::remove_locked_file` give a lock file that the system releases when its holder dies, so a sweeper can tell a live folder from a stale one. The API will change.

[Documentation](https://nicodes.github.io/aukio/)

## Requirements

Coroutines exist only on Goose `main`, not in a Goose release, so Aukio builds the Goose commit named in `goose.pin` from source.

- [Mise](https://mise.jdx.dev/), Git and Python 3.
- A system C compiler for native builds: clang or gcc on Linux and macOS, Visual Studio with the C++ tools on Windows.
- On Linux, the SDL development packages (X11 or Wayland headers) that the Goose build needs.

## Try it

```sh
git clone https://github.com/nicodes/aukio.git
cd aukio
mise run setup
mise exec -- goose run examples/hello/main.goose
```

`mise run setup` installs CMake, Ninja and Python from the lockfile, builds the pinned Goose compiler into `.artifacts/goose-build`, and writes the git-ignored `platform/aukio.goose` next to each example. Run `goose` through Mise, as above, or put `.artifacts/goose-build` on your PATH.

```text
hello ada 0
hello linus 0
hello ada 1
hello linus 1
hello ada 2
results 3 2
```

## Use it in a program

Import Aukio by tag from your own project, generate the file that selects the operating-system backend, and import it before your tasks.

```goose
import aukio from "github.com/nicodes/aukio@v0.9.1";
import platform.aukio;
import tasks;
```

Compile with the Goose commit in `goose.pin` (the release notes name it). Generate the platform file from a checkout of the same tag, naming your operating system (`linux`, `macos` or `windows`); the generator writes `platform/aukio.goose` in the directory you give it, next to your main file.

```sh
goose run tools/gen_platform.goose -- /path/to/your/program linux
```

Your coroutines go in any file. They are ordinary top-level functions that yield `aukio::Waits` and resume with `aukio::Event`, and your program declares one array per coroutine in a root struct:

```goose
coro fn greet(name: const u8[:], times: i64) -> i64 yield aukio::Waits resume aukio::Event {
    for i in times {
        print("hello ", name, " ", i);
        aukio::sleep(100);
    }
    return times;
}

root struct Tasks { greets: aukio::Cell<greet>[>..] = [] }
var tasks: Tasks = Tasks { .. };
```

Spawn tasks with `aukio::spawn(tasks, greet { "ada", 3 })`, drive them with `aukio::run(tasks)`, and read a result with `aukio::take_result(tasks.greets, handle)`. The [guides](https://nicodes.github.io/aukio/guide/) and the [API reference](https://nicodes.github.io/aukio/api/) cover the rest.

## Commands

| Command | What it does |
|---|---|
| `mise run help` | Lists the tasks (works offline). |
| `mise run setup` | Installs the locked tools, builds the pinned Goose compiler and writes the platform files. |
| `mise run build` | Builds every example natively, in release and debug, and checks what it prints. |
| `mise run test` | Runs `test:lint`, `test:unit`, `test:sim`, `test:integration`, `test:timing` and `test:security`. |
| `mise run test:timing` | The 60 Hz pacing test on the real clock (needs a C compiler; CI runs it on every system). |
| `mise run bench` | Runs the benchmarks in `benchmarks/` (resume cost, runtime microbenchmarks, echo server) against Tokio and writes `benchmarks/results/<date>-v<version>.json`; `mise run bench -- micro` runs one (Linux; needs Cargo and a C compiler). |
