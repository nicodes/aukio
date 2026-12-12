"""The child program of Aukio's child-process tests (tests/process/main.goose). Development only.

    python child.py <mode> [arguments]

Every mode flushes what it writes at once, so the parent sees it while the child still runs.
"""

import os
import signal
import subprocess
import sys
import time


def out(text, stream=None):
    stream = stream or sys.stdout
    stream.write(text)
    stream.flush()


def pattern(position, count):
    return bytes(((position + k) * 7 + ((position + k) >> 10)) & 255 for k in range(count))


def main(argv):
    mode = argv[1]
    if mode == "echo":
        for line in sys.stdin:
            out("echo: " + line.rstrip("\r\n") + "\n")
        return 0
    if mode == "exit":
        return int(argv[2])
    if mode == "streams":
        out("to stdout\n")
        out("to stderr\n", sys.stderr)
        return 3
    if mode == "big":
        total = int(argv[2])
        sent = 0
        stdout = sys.stdout.buffer
        while sent < total:
            n = min(65536, total - sent)
            stdout.write(pattern(sent, n))
            sent += n
        stdout.flush()
        return 0
    if mode == "sink":
        data = sys.stdin.buffer.read()
        out(f"got {len(data)} {sum(data) % 1000000007}\n")
        return 0
    if mode == "partial":
        out("abc")
        time.sleep(0.2)
        return 0
    if mode == "sleep":
        out("ready\n")
        time.sleep(600)
        return 0
    if mode == "ignore":
        if hasattr(signal, "SIGTERM") and os.name != "nt":
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
        out("ready\n")
        time.sleep(600)
        return 0
    if mode in ("grandchild", "orphaner"):
        grand = subprocess.Popen([sys.executable, __file__, "sleep"], stdout=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
        out(f"{grand.pid}\n")
        if mode == "orphaner":
            return 0
        time.sleep(600)
        return 0
    if mode == "alive":
        # Reports whether process `pid` is gone within two seconds.
        pid = int(argv[2])
        end = time.time() + 2
        while time.time() < end:
            if not running(pid):
                out("dead\n")
                return 0
            time.sleep(0.02)
        out("alive\n")
        return 0
    if mode == "pipes":
        # Echo NUL-delimited messages from the first descriptor or handle to the second.
        reader = open_number(int(argv[2]), os.O_RDONLY)
        writer = open_number(int(argv[3]), os.O_WRONLY)
        pending = b""
        while True:
            chunk = os.read(reader, 1 << 20)
            if not chunk:
                break
            pending += chunk
            while b"\0" in pending:
                message, pending = pending.split(b"\0", 1)
                data = message + b"\0"
                while data:
                    data = data[os.write(writer, data):]
        return 0
    if mode == "env":
        out(f"value={os.environ.get('AUKIO_TEST_VALUE', '-')} gone={'AUKIO_TEST_GONE' in os.environ} "
            f"dir={os.path.basename(os.getcwd())} args={'|'.join(argv[2:])}\n")
        return 0
    if mode == "fds":
        # The descriptors open beyond the standard three, found without opening any.
        found = []
        for fd in range(3, 1024):
            try:
                os.fstat(fd)
            except OSError:
                continue
            found.append(str(fd))
        out("fds: " + (",".join(found) or "none") + "\n")
        return 0
    if mode == "envorder":
        names = [name for name in os.environ]
        upper = [name.upper() for name in names]
        out(("sorted" if upper == sorted(upper) and "AAA_AUKIO_FIRST" in upper else "unsorted " + ",".join(names)) + "\n")
        return 0
    if mode == "tty":
        out("terminal: " + terminal() + "\n")
        return 0
    raise SystemExit(f"unknown mode {mode}")


def open_number(number, flags):
    """On Linux and macOS the number is a descriptor; on Windows it is either a C runtime descriptor (small) or an
    inherited handle value."""
    if os.name != "nt" or number < 64:
        return number
    import msvcrt
    return msvcrt.open_osfhandle(number, flags)


def running(pid):
    if os.name == "nt":
        import ctypes
        kernel32 = ctypes.windll.kernel32
        handle = kernel32.OpenProcess(0x1000 | 0x00100000, False, pid)
        if not handle:
            return False
        try:
            return kernel32.WaitForSingleObject(handle, 0) != 0
        finally:
            kernel32.CloseHandle(handle)
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    # A zombie still answers kill(0) and counts as alive here: a process is gone once it is reaped.
    return True


def terminal():
    """Whether this process can reach a terminal or console of its parent."""
    if os.name == "nt":
        # Whether this process shares a console with its parent.
        import ctypes
        kernel32 = ctypes.windll.kernel32
        ids = (ctypes.c_uint32 * 64)()
        count = kernel32.GetConsoleProcessList(ids, 64)
        return "open" if os.getppid() in list(ids[:min(count, 64)]) else "none"
    try:
        fd = os.open("/dev/tty", os.O_RDWR)
    except OSError:
        return "none"
    os.close(fd)
    return "open"


if __name__ == "__main__":
    sys.exit(main(sys.argv))
