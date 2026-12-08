"""Drive tests/terminal/unix.goose through a pseudo-terminal, as a terminal application would be driven.

    python tests/terminal/pty_test.py [native]

Checks, on Linux and macOS: input readiness on standard input through `watch_fd`, level-triggered reads, window
resizes (the terminal's size change raises SIGWINCH), interrupt and user signals, that a signal is blocked only while a
task waits for it, and that a signal the process started with blocked stays blocked. With `native` the program is
built first and run as an executable, otherwise it runs in process with `goose run`.
"""

import fcntl
import os
import pty
import select
import signal
import struct
import subprocess
import sys
import termios
import time
import tty
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from common import ROOT, goose_binary, goose_env  # noqa: E402

TIMEOUT = 60


class Terminal:
    """A child process whose standard streams are the slave side of a pseudo-terminal."""

    def __init__(self, command):
        self.output = ""
        self.seen = 0
        pid, fd = pty.fork()
        if pid == 0:
            # Block the user signal 1 before the program starts: the program must find it blocked, and leave it so.
            signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGUSR1})
            os.chdir(ROOT)
            os.execvpe(command[0], command, goose_env())
        self.pid, self.fd = pid, fd
        tty.setraw(fd)

    def expect(self, text):
        """Wait for `text` among the output not yet matched, and consume up to the end of it."""
        deadline = time.monotonic() + TIMEOUT
        while True:
            at = self.output.find(text, self.seen)
            if at >= 0:
                self.seen = at + len(text)
                return
            left = deadline - time.monotonic()
            if left <= 0:
                raise AssertionError(f"timed out waiting for {text!r}; output so far (tail):\n{self.output[-1500:]}")
            ready, _, _ = select.select([self.fd], [], [], left)
            if ready:
                try:
                    chunk = os.read(self.fd, 4096)
                except OSError:
                    chunk = b""
                if not chunk:
                    try:
                        _, status = os.waitpid(self.pid, 0)
                        how = f"exit status {os.waitstatus_to_exitcode(status)}"
                    except OSError:
                        how = "unknown status"
                    raise AssertionError(f"the program ended ({how}) while waiting for {text!r}; output:\n{self.output}")
                self.output += chunk.decode("utf-8", "replace").replace("\r\n", "\n")

    def send(self, data):
        os.write(self.fd, data)

    def resize(self, rows, cols):
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    def finish(self):
        deadline = time.monotonic() + TIMEOUT
        while time.monotonic() < deadline:
            done, status = os.waitpid(self.pid, os.WNOHANG)
            if done:
                return os.waitstatus_to_exitcode(status)
            try:
                chunk = os.read(self.fd, 4096)
                self.output += chunk.decode("utf-8", "replace").replace("\r\n", "\n")
            except OSError:
                time.sleep(0.05)
        os.kill(self.pid, signal.SIGKILL)
        raise AssertionError("the program did not exit")


def main(argv):
    goose = goose_binary()
    program = "tests/terminal/unix.goose"
    if len(argv) > 1 and argv[1] == "native":
        binary = ROOT / ".artifacts" / "terminal-unix"
        binary.parent.mkdir(exist_ok=True)
        subprocess.run([goose, "build", "--debug", program, "-o", str(binary)], cwd=ROOT, env=goose_env(), check=True)
        command = [str(binary), str(int(signal.SIGUSR1))]
    else:
        command = [goose, "run", "--debug", program, "--", str(int(signal.SIGUSR1))]
    term = Terminal(command)
    term.expect("original mask: interrupt 0 user1 1")
    term.expect("blocked at start: interrupt false user1 true")
    term.expect("ready")
    # The program waits for input, a resize and two signals at once, beside a timer.
    term.expect("beat while waiting: interrupt blocked true resize blocked true")
    term.send(b"abc")
    term.expect("read 3 first 97")
    term.send(b"x" * 70)
    term.expect("read 64 first 120")
    term.expect("read 6 first 120")
    term.resize(30, 100)
    term.expect("resized 1")
    term.resize(40, 120)
    term.expect("resized 2")
    os.kill(term.pid, signal.SIGINT)
    term.expect("interrupt 1 blocked now true user1 blocked true")
    os.kill(term.pid, signal.SIGUSR1)
    term.expect("user1 Err.Ok still blocked true")
    term.send(b"q")
    term.expect("read 1 first 113")
    term.expect("keys done 74")
    term.expect("resizes 2 interrupts 1")
    term.expect("blocked at end: interrupt false user1 true")
    term.expect("bye")
    code = term.finish()
    if code != 0:
        raise AssertionError(f"the program exited with {code}; output:\n{term.output}")
    print("ok the terminal program saw input, resizes and signals through a pseudo-terminal")


if __name__ == "__main__":
    main(sys.argv)
