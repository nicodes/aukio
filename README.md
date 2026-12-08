<!-- Generated from private documentation source. Do not edit directly. Source SHA256: 5612f73800c9c3b528087fba66836afb7bb717debc0a21a3915229c17ae42d2f -->

# Aukio

Aukio is an async runtime for Goose. Tasks are Goose coroutines that wait with ordinary calls, such as `aukio_sleep(100)`. A task table that the application declares holds the coroutine frames, and `aukio::run` drives them.

Aukio is early. Today it runs on a simulated operating system: a scheduler and task table, cancellation with a grace period, a hierarchical timer wheel, select and join, channels and sync primitives, and a deterministic backend with in-memory streams and fault injection (`aukio_testing::use_sim(seed)`), so the same seed repeats a run exactly. Real sockets and operating-system waiting are not there yet, and the API will change.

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

Import Aukio by commit from your own project (there is no release yet), generate the file that selects the operating-system backend, and import it before your tasks.

```goose
import aukio from "github.com/nicodes/aukio@COMMIT";
import platform.aukio;
import tasks;
```

Replace `COMMIT` with a commit of `nicodes/aukio`, and compile with the Goose commit in `goose.pin`. Generate the platform file from a checkout of that commit, naming your operating system (`linux`, `macos` or `windows`); the generator writes `platform/aukio.goose` in the directory you give it, next to your main file.

```sh
goose run tools/gen_platform.goose -- /path/to/your/program linux
```

Your coroutines go in any file. They are top-level functions that yield `aukio::Waits` and resume with `aukio::Event`, and your program declares one array per coroutine in a root struct:

```goose
coro fn greet(name: const u8[:], times: i64) -> i64 yield aukio::Waits resume aukio::Event {
    for i in times {
        print("hello ", name, " ", i);
        aukio_sleep(100);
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
| `mise run test` | Runs `test:lint`, `test:unit`, `test:integration` and `test:security`. |
