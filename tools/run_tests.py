"""Run Aukio's Goose test programs and compare their output with tests/expected/*.out.

    python tools/run_tests.py unit          # examples, layout and platform programs
    python tools/run_tests.py security      # aborts and the platform generator's input checks
    python tools/run_tests.py integration   # a consumer package importing Aukio, sockets, child processes, the file-system primitives and the terminal tests
    python tools/run_tests.py timing        # the 60 Hz pacing test
    python tools/run_tests.py sim           # the seeded wake-protocol fuzzer
    python tools/run_tests.py check         # type-check every example and test program

Programs run on both Goose backends: in process (`goose run --debug`, TinyCC) and as native executables
(`goose build --debug`, the system C compiler). Set AUKIO_NATIVE=0 to skip the native backend on a machine
without a C compiler. An expected file may contain `{os}`, replaced by the operating system's name.
"""

from itertools import permutations
import os
import platform
import shutil
import subprocess
import time
import sys
import tempfile

from common import ARTIFACTS, EXE, ROOT, goose_binary, goose_env, os_name

EXPECTED = ROOT / "tests" / "expected"
NATIVE = os.environ.get("AUKIO_NATIVE", "1") != "0"
TIMEOUT = 120

# (program, arguments, expected output file, also run natively)
UNIT = [
    ("examples/hello/main.goose", [], "hello.out"),
    ("examples/client/main.goose", [], "client.out"),
    ("examples/gameloop/main.goose", [], "gameloop.out"),
    ("examples/timeouts/main.goose", [], "timeouts.out"),
    ("examples/channels/main.goose", [], "channels.out"),
    ("examples/simulation/main.goose", [], "simulation.out"),
    ("examples/supervisor/main.goose", [], "supervisor.out"),
    ("tests/layout/app/main.goose", [], "layout.out"),
    ("tests/platform/main.goose", ["{os}"], "platform.out"),
    ("tests/unit/tasks.goose", [], "unit_tasks.out"),
    ("tests/unit/time.goose", [], "unit_time.out"),
    ("tests/unit/comb.goose", [], "unit_comb.out"),
    ("tests/unit/sync.goose", [], "unit_sync.out"),
    ("tests/unit/copy.goose", [], "unit_copy.out"),
    ("tests/unit/sim.goose", [], "unit_sim.out"),
    ("tests/unit/net.goose", [], "unit_net.out"),
    ("tests/unit/wake.goose", [], "unit_wake.out"),
    ("tests/unit/deprecated.goose", [], "unit_deprecated.out"),
    ("tests/unit/process.goose", [], "unit_process.out"),
    ("tests/unit/fs.goose", [], "unit_fs.out"),
    ("tests/real/timers.goose", [], "real_timers.out"),
    ("benchmarks/resume/main.goose", ["check"], "resume_bench.out"),
]
# (program, text the abort must print)
SIM = [
    ("tests/sim/fuzz.goose", [], "sim_fuzz.out"),
]

ABORTS = [
    ("tests/security/unknown_kind.goose", "task table has no array"),
    ("tests/security/unfinished_result.goose", "has not finished"),
    ("tests/security/stale_handle.goose", "a stale task handle was used"),
    ("tests/security/stale_stream.goose", "a stale stream or source was used"),
    ("tests/security/deadlock.goose", "deadlock, every task waits for something that cannot happen"),
    ("tests/security/second_reader.goose", "a second task waits to read the same source"),
    ("tests/security/select_overflow.goose", "wait on more than 8 interests together"),
]
LAYOUT_IMPORTS = [
    'import aukio from "../../..";',
    'import library from "../library";',
    "import platform.aukio;",
    "import handlers;",
]


def expected_text(name):
    return (EXPECTED / name).read_text(encoding="utf-8").replace("{os}", os_name())


def execute(command, **kwargs):
    done = subprocess.run([str(part) for part in command], cwd=ROOT, env=goose_env(), capture_output=True,
                          text=True, timeout=TIMEOUT, **kwargs)
    return done


def check_output(label, done, want):
    if done.returncode != 0:
        raise AssertionError(f"{label} exited {done.returncode}\n{done.stdout}{done.stderr}")
    if done.stdout != want:
        raise AssertionError(f"{label} printed unexpected output\n--- expected\n{want}--- actual\n{done.stdout}{done.stderr}")


def unit():
    run_programs(UNIT, layout=True)


def sim():
    """The seeded wake-protocol fuzzer and the runtime invariants, on both Goose backends."""
    run_programs(SIM, layout=False)


def run_programs(programs_to_run, layout):
    goose = goose_binary()
    stage = tempfile.mkdtemp(prefix="aukio-test-", dir=ensure_artifacts())
    try:
        for program, arguments, expected in programs_to_run:
            args = [a.replace("{os}", os_name()) for a in arguments]
            want = expected_text(expected)
            check_output(f"{program} (run)", execute([goose, "run", "--debug", program, "--", *args]), want)
            if NATIVE:
                binary = os.path.join(stage, program.replace("/", "_") + EXE)
                built = execute([goose, "build", "--debug", program, "-o", binary])
                if built.returncode != 0:
                    raise AssertionError(f"{program} did not build\n{built.stdout}{built.stderr}")
                check_output(f"{program} (native)", execute([binary, *args]), want)
            print(f"ok {program}")
        if layout:
            layout_orders(goose)
    finally:
        shutil.rmtree(stage, ignore_errors=True)


def layout_orders(goose):
    """The three-package program must build with its four imports in any order."""
    app = ROOT / "tests" / "layout" / "app"
    source = (app / "main.goose").read_text(encoding="utf-8")
    body = source.split("fn main()", 1)[1]
    want = expected_text("layout.out")
    scratch = app / "order_probe.goose"
    try:
        for index, order in enumerate(permutations(LAYOUT_IMPORTS)):
            scratch.write_text("\n".join(order) + "\nfn main()" + body, encoding="utf-8")
            check_output(f"layout import order {index}", execute([goose, "run", "--debug", scratch]), want)
    finally:
        scratch.unlink(missing_ok=True)
    print("ok tests/layout/app in all 24 import orders")


def programs():
    """Every program in the repository that imports Aukio: the examples and the test programs."""
    found = sorted(str(path.relative_to(ROOT)).replace(os.sep, "/") for path in (ROOT / "examples").glob("*/main.goose"))
    for directory in ("tests/unit", "tests/sim", "tests/security", "tests/real"):
        found += sorted(str(path.relative_to(ROOT)).replace(os.sep, "/") for path in (ROOT / directory).glob("*.goose"))
    # The terminal programs bind their own system libraries, so only the one for this system is checked.
    return found + ["tests/platform/main.goose", "tests/layout/app/main.goose", net_program(), PROCESS_PROGRAM, FS_PROGRAM] + [p for p in [terminal_program()] if (ROOT / p).exists()]


def check():
    """`goose check` every program (draft 36: the package entry itself is not checked, the programs that import it are)."""
    goose = goose_binary()
    # The benchmark's frames are deliberately larger than the budget, so it is type-checked but not budgeted.
    for program in programs() + ["benchmarks/resume/main.goose", "benchmarks/echo/main.goose", "benchmarks/micro/main.goose",
                                     "benchmarks/fs/main.goose"]:
        done = execute([goose, "check", program])
        if done.returncode != 0:
            raise AssertionError(f"{program} does not type-check\n{done.stdout}{done.stderr}")
    print(f"ok {len(programs()) + 1} programs type-check")
    sys.path.insert(0, str(ROOT / "tools"))
    import frames
    frames.report(programs())
    print("ok every task frame is within its size budget")
    frames.report_connection()
    print("ok the runtime's memory per idle connection is within its budget")


def aborts():
    goose = goose_binary()
    for program, text in ABORTS:
        done = execute([goose, "run", "--debug", program])
        if done.returncode == 0 or text not in done.stdout + done.stderr:
            raise AssertionError(f"{program} should abort with {text!r}\n{done.stdout}{done.stderr}")
        print(f"ok {program} aborts")


def generator():
    """The generator must refuse anything that is not a known operating system, and must write nothing."""
    goose = goose_binary()
    with tempfile.TemporaryDirectory(prefix="aukio-generator-", dir=ensure_artifacts()) as stage:
        for bad in ("", "bsd", "Linux", "linux;", "linux\nimport evil;", "../linux", "windows.goose", "linux windows"):
            target = os.path.join(stage, "program")
            os.makedirs(target, exist_ok=True)
            done = execute([goose, "run", "tools/gen_platform.goose", "--", target, bad])
            if done.returncode == 0 or os.path.exists(os.path.join(target, "platform")):
                raise AssertionError(f"the generator accepted {bad!r}")
        good = os.path.join(stage, "good")
        os.makedirs(good)
        check = execute([goose, "run", "tools/gen_platform.goose", "--", good, "macos"])
        if check.returncode != 0:
            raise AssertionError(check.stderr)
        text = open(os.path.join(good, "platform", "aukio.goose"), encoding="utf-8").read()
        if "import aukio.sys.macos;" not in text or text.count("import") != 1:
            raise AssertionError(f"unexpected generated file:\n{text}")
    print("ok the platform generator rejects unknown operating systems")


def stage_package(stage):
    """Copy what a package consumer receives: everything aukio.build does not exclude."""
    package = os.path.join(stage, "aukio")
    os.makedirs(package)
    for name in ("aukio.goose", "aukio.build"):
        shutil.copyfile(ROOT / name, os.path.join(package, name))
    for name in ("src", "sys"):
        shutil.copytree(ROOT / name, os.path.join(package, name))
    return package


def consume(consumer, import_line, label):
    """Run examples/hello as a separate package's consumer, with its own generated platform file."""
    source = (ROOT / "examples" / "hello")
    for name in ("main.goose", "tasks.goose"):
        text = (source / name).read_text(encoding="utf-8").replace('import aukio from "../..";', import_line)
        with open(os.path.join(consumer, name), "w", encoding="utf-8", newline="\n") as handle:
            handle.write(text)
    generated = execute([goose_binary(), "run", "tools/gen_platform.goose", "--", consumer, os_name()])
    if generated.returncode != 0:
        raise AssertionError(generated.stderr)
    done = subprocess.run([goose_binary(), "run", "--debug", os.path.join(consumer, "main.goose")],
                          cwd=consumer, env=dict(goose_env(), GOOSE_HOME=os.path.join(os.path.dirname(consumer), "home")),
                          capture_output=True, text=True, timeout=TIMEOUT)
    check_output(label, done, expected_text("hello.out"))
    print(f"ok {label}")


def integration():
    """A program outside the repository imports Aukio as a package and selects the backend with its own platform file."""
    with tempfile.TemporaryDirectory(prefix="aukio-consumer-", dir=ensure_artifacts()) as stage:
        stage = os.path.realpath(stage)
        stage_package(stage)
        consumer = os.path.join(stage, "staged")
        os.makedirs(consumer)
        consume(consumer, 'import aukio from "../aukio";', "staged package consumer")
        ref = os.environ.get("AUKIO_FETCH_REF")
        if ref:
            # The package manager fetches the commit over git, as a real consumer would.
            fetched = os.path.join(stage, "fetched")
            os.makedirs(fetched)
            consume(fetched, f'import aukio from "github.com/nicodes/aukio@{ref}";', f"git consumer at {ref[:8]}")


# The systems whose terminal waits are tested through a pseudo-terminal or ConPTY so far.
TERMINAL_SYSTEMS = {"linux", "macos", "windows"}


def terminal_program():
    return "tests/terminal/windows.goose" if os_name() == "windows" else "tests/terminal/unix.goose"


def net_program():
    """Real sockets exist on Linux and macOS; Windows has a program that checks the calls report `Err.Unsupported`."""
    return "tests/net/windows.goose" if os_name() == "windows" else "tests/net/main.goose"


def trace_hang(command):
    """After a timeout, run the program again under a pseudo-terminal, which makes its output line buffered, and print how far it got."""
    import pty
    import select
    import signal
    master, slave = pty.openpty()
    child = subprocess.Popen([str(part) for part in command], cwd=ROOT, env=goose_env(), stdin=slave, stdout=slave, stderr=slave, close_fds=True)
    os.close(slave)
    seen = b""
    end = time.time() + 45
    while time.time() < end:
        ready, _, _ = select.select([master], [], [], 1)
        if ready:
            try:
                chunk = os.read(master, 4096)
            except OSError:
                break
            if not chunk:
                break
            seen += chunk
        if child.poll() is not None:
            break
    child.send_signal(signal.SIGKILL)
    print("--- the program hung; its output up to the hang:\n" + seen.decode("utf-8", "replace"), flush=True)


def network():
    """Real TCP over loopback on both Goose backends. Lines starting with "note" are informational, so they are not compared."""
    program = net_program()
    want = "".join(line for line in expected_text("net_windows.out" if os_name() == "windows" else "net.out").splitlines(keepends=True))
    goose = goose_binary()
    stage = tempfile.mkdtemp(prefix="aukio-net-", dir=ensure_artifacts())

    def compared(done):
        done.stdout = "".join(line for line in done.stdout.splitlines(keepends=True) if not line.startswith("note"))
        return done

    try:
        try:
            first = execute([goose, "run", "--debug", program])
        except subprocess.TimeoutExpired:
            trace_hang([goose, "run", "--debug", program])
            raise
        check_output(f"{program} (run)", compared(first), want)
        if NATIVE:
            binary = os.path.join(stage, "net" + EXE)
            built = execute([goose, "build", "--debug", program, "-o", binary])
            if built.returncode != 0:
                raise AssertionError(f"{program} did not build\n{built.stdout}{built.stderr}")
            check_output(f"{program} (native)", compared(execute([binary])), want)
    finally:
        shutil.rmtree(stage, ignore_errors=True)
    print(f"ok {program}")


PROCESS_PROGRAM = "tests/process/main.goose"
PROCESS_FIXTURE = ".artifacts/process-fixture"


def process_fixture():
    """Files the child-process test runs: tool.sh, a decoy of the same relative name under other/, and a batch file."""
    root = ROOT / PROCESS_FIXTURE
    shutil.rmtree(root, ignore_errors=True)
    (root / "other" / PROCESS_FIXTURE).mkdir(parents=True)
    for path, word in ((root / "tool.sh", "real"), (root / "other" / PROCESS_FIXTURE / "tool.sh", "decoy")):
        path.write_text(f"#!/bin/sh\necho {word}\n", encoding="utf-8")
        path.chmod(0o755)
    (root / "x.bat").write_text("@echo batch\r\n", encoding="utf-8")


def block_syscalls(numbers):
    """Runs in the child before exec: a seccomp filter makes the given system calls fail with ENOSYS."""
    import ctypes
    import struct
    arch = {"x86_64": 0xC000003E, "aarch64": 0xC00000B7}[platform.machine()]
    allow, enosys = 0x7FFF0000, 0x00050000 | 38

    def op(code, k, jt=0, jf=0):
        return struct.pack("HBBI", code, jt, jf, k)

    checks = [op(0x15, nr, len(numbers) - i, 0) for i, nr in enumerate(numbers)]
    program = b"".join([op(0x20, 4), op(0x15, arch, 1, 0), op(0x06, allow), op(0x20, 0), *checks,
                        op(0x06, allow), op(0x06, enosys)])
    buffer = ctypes.create_string_buffer(program)

    class Program(ctypes.Structure):
        _fields_ = [("len", ctypes.c_ushort), ("filter", ctypes.c_void_p)]

    fprog = Program(len(program) // 8, ctypes.addressof(buffer))
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.prctl(38, 1, 0, 0, 0) != 0 or libc.prctl(22, 2, ctypes.byref(fprog), 0, 0) != 0:
        raise OSError(ctypes.get_errno(), "seccomp")


def block_close_range():
    """close_range and pidfd_open fail, as on kernels before 5.11 and 5.3: Aukio lists /proc/self/fd instead."""
    block_syscalls([434, 436])


def block_close_range_and_getdents():
    """close_range, pidfd_open and getdents64 fail: Aukio marks every number up to the descriptor limit."""
    block_syscalls([434, 436, 217 if platform.machine() == "x86_64" else 61])


def ignore_sigchld_and_sigpipe():
    """Runs in the child before exec: the program starts with SIGCHLD and SIGPIPE ignored, which exec keeps."""
    import signal
    signal.signal(signal.SIGCHLD, signal.SIG_IGN)
    signal.signal(signal.SIGPIPE, signal.SIG_IGN)


def processes():
    """Real child processes on both Goose backends: a Python child (tests/process/child.py, run by this interpreter)
    driven through pipes. The expected output is the same on every system. On Linux and macOS the program inherits a
    descriptor without close-on-exec that no child may see, and the native build runs again with SIGCHLD and SIGPIPE
    ignored; on Linux it runs again with close_range and pidfd_open blocked, and once more with getdents64 blocked too
    and 600 inherited descriptors."""
    want = expected_text("process.out")
    goose = goose_binary()
    child = str(ROOT / "tests" / "process" / "child.py")
    process_fixture()
    arguments = [sys.executable, child, PROCESS_FIXTURE]
    unix = os_name() != "windows"
    leaked = os.open(os.devnull, os.O_RDONLY) if unix else None
    if leaked is not None:
        os.set_inheritable(leaked, True)

    def launch(command, env=None, preexec=None):
        return subprocess.run([str(part) for part in command], cwd=ROOT, env=env or goose_env(), capture_output=True,
                              text=True, timeout=TIMEOUT, pass_fds=(leaked,) if unix else (), preexec_fn=preexec)

    stage = tempfile.mkdtemp(prefix="aukio-process-", dir=ensure_artifacts())
    try:
        try:
            first = launch([goose, "run", "--debug", PROCESS_PROGRAM, "--", *arguments])
        except subprocess.TimeoutExpired:
            if unix:
                trace_hang([goose, "run", "--debug", PROCESS_PROGRAM, "--", *arguments])
            raise
        check_output(f"{PROCESS_PROGRAM} (run)", first, want)
        if NATIVE:
            binary = os.path.join(stage, "process" + EXE)
            built = execute([goose, "build", "--debug", PROCESS_PROGRAM, "-o", binary])
            if built.returncode != 0:
                raise AssertionError(f"{PROCESS_PROGRAM} did not build\n{built.stdout}{built.stderr}")
            check_output(f"{PROCESS_PROGRAM} (native)", launch([binary, *arguments]), want)
            if unix:
                env = dict(goose_env(), AUKIO_TEST_SIGPIPE="ign")
                check_output(f"{PROCESS_PROGRAM} (native, SIGCHLD and SIGPIPE ignored)",
                             launch([binary, *arguments], env=env, preexec=ignore_sigchld_and_sigpipe), want)
            if os_name() == "linux" and platform.machine() in ("x86_64", "aarch64"):
                print(f"kernel {platform.release()} {platform.machine()}: rerun with close_range and pidfd_open blocked")
                check_output(f"{PROCESS_PROGRAM} (native, without close_range and pidfd_open)",
                             launch([binary, *arguments], preexec=block_close_range), want)
                # And without getdents64, with hundreds of descriptors the program inherited and no child may see.
                many = [os.open(os.devnull, os.O_RDONLY) for _ in range(600)]
                try:
                    for fd in many:
                        os.set_inheritable(fd, True)
                    # Python cannot start without getdents64, so this run checks descriptors with /bin/sh only.
                    run = subprocess.run([binary, *arguments], cwd=ROOT, env=dict(goose_env(), AUKIO_TEST_FDS_ONLY="1"),
                                         capture_output=True,
                                         text=True, timeout=TIMEOUT, pass_fds=(leaked, *many),
                                         preexec_fn=block_close_range_and_getdents)
                finally:
                    for fd in many:
                        os.close(fd)
                check_output(f"{PROCESS_PROGRAM} (native, without close_range, pidfd_open and getdents64)", run,
                             "descriptors the child has beyond the standard three: fds: none\n"
                             "with an extra pipe on 5: Err.Ok fds: 5,\nheld: 0\n")
    finally:
        if leaked is not None:
            os.close(leaked)
        shutil.rmtree(stage, ignore_errors=True)
    print(f"ok {PROCESS_PROGRAM}")


FS_PROGRAM = "tests/fs/main.goose"


def filesystem():
    """The file-system primitives against adversarial trees and lock holders (tools/fs_tests.py)."""
    from fs_tests import filesystem as run_filesystem
    run_filesystem(ROOT, goose_binary(), goose_env(), NATIVE, ensure_artifacts())


def terminal():
    """A program waiting on a terminal, driven through a pseudo-terminal (Linux, macOS) or ConPTY (Windows)."""
    if os_name() not in TERMINAL_SYSTEMS:
        print(f"skipped: the {os_name()} terminal test is not written yet")
        return
    if os_name() == "windows":
        scripts = ["tests/terminal/conpty_test.py"]
    else:
        scripts = ["tests/terminal/pty_test.py"]
    for script in scripts:
        for mode in (["run", "native"] if NATIVE else ["run"]):
            done = subprocess.run([sys.executable, str(ROOT / script), mode], cwd=ROOT, env=goose_env(), text=True,
                                  capture_output=True, timeout=300)
            if done.returncode != 0:
                raise AssertionError(f"{script} ({mode}) failed\n{done.stdout}{done.stderr}")
            print(f"{done.stdout.strip()} ({mode})")


def timing():
    """The 60 Hz pacing test. It gates on x64 Linux and Windows and only reports on macOS and arm64 Linux, whose shared
    virtual machines pause for several milliseconds at random (an 8 ms stall measured on the arm64 runner while the same
    code held 40 microseconds on x64); a real-Mac check is separate."""
    goose = goose_binary()
    program = "tests/real/jitter.goose"
    mode = "report" if os_name() == "macos" or platform.machine().lower() in ("aarch64", "arm64") else "gate"
    stage = tempfile.mkdtemp(prefix="aukio-timing-", dir=ensure_artifacts())
    try:
        done = execute([goose, "run", "--debug", program, "--", mode])
        print(done.stdout, end="")
        if done.returncode != 0:
            raise AssertionError(f"{program} (run, {mode}) failed\n{done.stderr}")
        if NATIVE:
            binary = os.path.join(stage, "jitter" + EXE)
            built = execute([goose, "build", program, "-o", binary])
            if built.returncode != 0:
                raise AssertionError(f"{program} did not build\n{built.stdout}{built.stderr}")
            done = execute([binary, mode])
            print(done.stdout, end="")
            if done.returncode != 0:
                raise AssertionError(f"{program} (native, {mode}) failed\n{done.stderr}")
    finally:
        shutil.rmtree(stage, ignore_errors=True)
    print(f"ok 60 Hz pacing ({mode})")


def ensure_artifacts():
    ARTIFACTS.mkdir(exist_ok=True)
    return str(ARTIFACTS)


def main(argv):
    groups = {"unit": [unit], "security": [aborts, generator], "integration": [integration, network, processes, filesystem, terminal], "check": [check], "sim": [sim],
              "timing": [timing]}
    if len(argv) != 2 or argv[1] not in groups:
        raise SystemExit(__doc__)
    for step in groups[argv[1]]:
        step()


if __name__ == "__main__":
    main(sys.argv)
