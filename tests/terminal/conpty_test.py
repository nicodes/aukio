"""Drive tests/terminal/windows.goose through a Windows pseudoconsole (ConPTY), with ctypes only.

    python tests/terminal/conpty_test.py [run|native]

Checks, on Windows: console input readiness through `watch_console` (typed characters wake the wait, and the task
reads every record before waiting again), window resizes through `aukio::resized`, and timers beside both. A ConPTY
host starts the child with STARTF_USESTDHANDLES and null standard handles, or the child would inherit the host's own
redirected handles instead of the pseudoconsole. The child is `goose run` in process, or a built executable with
`native`.
"""

from pathlib import Path
import ctypes
import os
import re
import subprocess
import sys
import threading
import time
from ctypes import wintypes as wt

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
from common import goose_binary, goose_env  # noqa: E402

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
H = ctypes.c_void_p

class COORD(ctypes.Structure):
    _fields_ = [("X", ctypes.c_short), ("Y", ctypes.c_short)]

class STARTUPINFOW(ctypes.Structure):
    _fields_ = [("cb", wt.DWORD), ("lpReserved", wt.LPWSTR), ("lpDesktop", wt.LPWSTR), ("lpTitle", wt.LPWSTR),
                ("dwX", wt.DWORD), ("dwY", wt.DWORD), ("dwXSize", wt.DWORD), ("dwYSize", wt.DWORD),
                ("dwXCountChars", wt.DWORD), ("dwYCountChars", wt.DWORD), ("dwFillAttribute", wt.DWORD),
                ("dwFlags", wt.DWORD), ("wShowWindow", wt.WORD), ("cbReserved2", wt.WORD),
                ("lpReserved2", ctypes.c_void_p), ("hStdInput", H), ("hStdOutput", H), ("hStdError", H)]

class STARTUPINFOEXW(ctypes.Structure):
    _fields_ = [("StartupInfo", STARTUPINFOW), ("lpAttributeList", ctypes.c_void_p)]

class PROCESS_INFORMATION(ctypes.Structure):
    _fields_ = [("hProcess", H), ("hThread", H), ("dwProcessId", wt.DWORD), ("dwThreadId", wt.DWORD)]

k32.CreatePipe.argtypes = [ctypes.POINTER(H), ctypes.POINTER(H), ctypes.c_void_p, wt.DWORD]
k32.CreatePseudoConsole.argtypes = [COORD, H, H, wt.DWORD, ctypes.POINTER(H)]
k32.CreatePseudoConsole.restype = ctypes.c_long
k32.ResizePseudoConsole.argtypes = [H, COORD]
k32.ResizePseudoConsole.restype = ctypes.c_long
k32.ClosePseudoConsole.argtypes = [H]
k32.InitializeProcThreadAttributeList.argtypes = [ctypes.c_void_p, wt.DWORD, wt.DWORD, ctypes.POINTER(ctypes.c_size_t)]
k32.UpdateProcThreadAttribute.argtypes = [ctypes.c_void_p, wt.DWORD, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_void_p]
k32.CreateProcessW.argtypes = [wt.LPCWSTR, wt.LPWSTR, ctypes.c_void_p, ctypes.c_void_p, wt.BOOL, wt.DWORD, ctypes.c_void_p, wt.LPCWSTR, ctypes.c_void_p, ctypes.POINTER(PROCESS_INFORMATION)]
k32.ReadFile.argtypes = [H, ctypes.c_void_p, wt.DWORD, ctypes.POINTER(wt.DWORD), ctypes.c_void_p]
k32.WriteFile.argtypes = [H, ctypes.c_void_p, wt.DWORD, ctypes.POINTER(wt.DWORD), ctypes.c_void_p]
k32.WaitForSingleObject.argtypes = [H, wt.DWORD]
k32.TerminateProcess.argtypes = [H, wt.UINT]
k32.GetExitCodeProcess.argtypes = [H, ctypes.POINTER(wt.DWORD)]
k32.CloseHandle.argtypes = [H]

ROWS, COLS = 30, 240

class Pty:
    def __init__(self, cmdline):
        in_r, in_w, out_r, out_w = H(), H(), H(), H()
        assert k32.CreatePipe(ctypes.byref(in_r), ctypes.byref(in_w), None, 0)
        assert k32.CreatePipe(ctypes.byref(out_r), ctypes.byref(out_w), None, 0)
        self.hpc = H()
        hr = k32.CreatePseudoConsole(COORD(COLS, ROWS), in_r, out_w, 0, ctypes.byref(self.hpc))
        if hr != 0:
            raise OSError("CreatePseudoConsole hr=0x%x" % (hr & 0xFFFFFFFF))
        self.in_w, self.out_r = in_w, out_r
        k32.CloseHandle(in_r); k32.CloseHandle(out_w)
        size = ctypes.c_size_t(0)
        k32.InitializeProcThreadAttributeList(None, 1, 0, ctypes.byref(size))
        self.attr = (ctypes.c_char * size.value)()
        assert k32.InitializeProcThreadAttributeList(self.attr, 1, 0, ctypes.byref(size))
        # PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE = 0x20016; lpValue is the HPCON itself
        assert k32.UpdateProcThreadAttribute(self.attr, 0, 0x20016, self.hpc, ctypes.sizeof(H), None, None), ctypes.get_last_error()
        si = STARTUPINFOEXW()
        si.StartupInfo.cb = ctypes.sizeof(STARTUPINFOEXW)
        # without USESTDHANDLES the child inherits the parent's redirected std handles instead of the pseudoconsole
        si.StartupInfo.dwFlags = 0x100
        si.lpAttributeList = ctypes.addressof(self.attr)
        pi = PROCESS_INFORMATION()
        buf = ctypes.create_unicode_buffer(cmdline)
        ok = k32.CreateProcessW(None, buf, None, None, False, 0x80000, None, None, ctypes.byref(si), ctypes.byref(pi))
        if not ok:
            raise OSError("CreateProcessW failed, lasterror=%d" % ctypes.get_last_error())
        self.proc = pi.hProcess
        self.raw = bytearray()
        self.lock = threading.Lock()
        threading.Thread(target=self._reader, daemon=True).start()

    def _reader(self):
        buf = (ctypes.c_char * 4096)()
        n = wt.DWORD()
        while True:
            if not k32.ReadFile(self.out_r, buf, 4096, ctypes.byref(n), None) or n.value == 0:
                break
            with self.lock:
                self.raw += buf[:n.value]

    def write(self, s):
        data = s.encode()
        n = wt.DWORD()
        k32.WriteFile(self.in_w, data, len(data), ctypes.byref(n), None)

    def resize(self, rows, cols):
        hr = k32.ResizePseudoConsole(self.hpc, COORD(cols, rows))
        if hr != 0:
            raise OSError("ResizePseudoConsole hr=0x%x" % (hr & 0xFFFFFFFF))

    def alive(self):
        return k32.WaitForSingleObject(self.proc, 0) == 258

    def exit_code(self):
        c = wt.DWORD()
        k32.GetExitCodeProcess(self.proc, ctypes.byref(c))
        return c.value

    def text(self):
        with self.lock:
            s = bytes(self.raw).decode("utf-8", "replace")
        s = re.sub(r"\x1b\[[0-9;]*[Hf]", "\n", s)
        s = re.sub(r"\x1b\[[0-9;?]*[ -/]*[@-~]", "", s)
        s = re.sub(r"\x1b\][^\x07\x1b]*(\x07|\x1b\\)", "", s)
        s = re.sub(r"\x1b[()][A-Za-z0-9]", "", s)
        return s.replace("\r\n", "\n").replace("\r", "\n")



TIMEOUT = 90


def expect(pty, text, state):
    """Wait for `text` in the cleaned output after the last match, and move past it."""
    deadline = time.time() + TIMEOUT
    while time.time() < deadline:
        screen = pty.text()
        at = screen.find(text, state["pos"])
        if at >= 0:
            state["pos"] = at + len(text)
            return
        if not pty.alive() and screen.find(text, state["pos"]) < 0:
            time.sleep(0.5)
            at = pty.text().find(text, state["pos"])
            if at >= 0:
                state["pos"] = at + len(text)
                return
            raise AssertionError("the program ended while waiting for %r; output:\n%s" % (text, pty.text()[-2000:]))
        time.sleep(0.05)
    raise AssertionError("timed out waiting for %r; output (tail):\n%s" % (text, pty.text()[-2000:]))


def main(argv):
    goose = goose_binary()
    program = "tests/terminal/windows.goose"
    os.environ.update(goose_env())
    if len(argv) > 1 and argv[1] == "native":
        binary = ROOT / ".artifacts" / "terminal-windows.exe"
        binary.parent.mkdir(exist_ok=True)
        subprocess.run([goose, "build", "--debug", program, "-o", str(binary)], cwd=ROOT, env=goose_env(), check=True)
        command = '"%s"' % binary
    else:
        command = '"%s" run --debug %s' % (goose, program)
    os.chdir(ROOT)
    pty = Pty(command)
    state = {"pos": 0}
    try:
        expect(pty, "ready", state)
        expect(pty, "beat 0", state)
        pty.write("abc")
        expect(pty, "key 97", state)
        expect(pty, "key 98", state)
        expect(pty, "key 99", state)
        pty.resize(ROWS + 10, COLS - 20)
        expect(pty, "resized 1", state)
        pty.resize(ROWS + 5, COLS - 40)
        expect(pty, "resized 2", state)
        pty.write("q")
        expect(pty, "keys done", state)
        expect(pty, "resizes 2", state)
        expect(pty, "bye", state)
        for _ in range(100):
            if not pty.alive():
                break
            time.sleep(0.1)
        if pty.alive():
            raise AssertionError("the program did not exit")
        code = pty.exit_code()
        if code != 0:
            raise AssertionError("the program exited with %d; output:\n%s" % (code, pty.text()[-2000:]))
    finally:
        if pty.alive():
            k32.TerminateProcess(pty.proc, 1)
    print("ok the console program saw input, resizes and timers through ConPTY")


if __name__ == "__main__":
    main(sys.argv)
