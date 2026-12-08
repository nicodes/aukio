"""Drive a child through a Windows pseudoconsole (ConPTY) with ctypes only.

usage: python -I conpty_harness.py <console|net> <timeout_s> -- <command> [args...]
The child (a Goose probe) prints 'MARK <name> [port=N]' lines; the scenario reacts to them
by typing, resizing, or acting as a TCP peer.
"""
import ctypes, sys, threading, time, re, socket
from ctypes import wintypes as wt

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
t_start = time.time()

def log(msg):
    print("[harness %7.2fs] %s" % (time.time() - t_start, msg), flush=True)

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
        log("ResizePseudoConsole(%d,%d) hr=%d" % (cols, rows, hr))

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

class Scenario:
    def __init__(self, pty, name):
        self.pty, self.name, self.done = pty, name, set()
        self.peer = None

    def on_mark(self, mark, arg):
        p = self.pty
        if self.name == "console":
            if mark == "wait_typed": time.sleep(1.0); p.write("a")
            elif mark == "wait_resize": time.sleep(1.0); p.resize(ROWS + 11, COLS - 10)
            elif mark == "wait_focus": time.sleep(0.5); p.write("\x1b[I"); time.sleep(0.3); p.write("\x1b[O")
        else:
            if mark == "net_listening":
                time.sleep(1.5)
                self.peer = socket.create_connection(("127.0.0.1", int(arg)), timeout=10)
                log("peer connected")
            elif mark == "wait_data": time.sleep(1.0); self.peer.sendall(b"ping"); log("peer sent ping")
            elif mark == "wait_console": time.sleep(1.0); p.write("k")
            elif mark == "both": time.sleep(0.2); p.write("m")
            elif mark == "wait_close": time.sleep(0.5); self.peer.close(); log("peer closed")

def main():
    name, timeout = sys.argv[1], float(sys.argv[2])
    cmd = sys.argv[sys.argv.index("--") + 1:]
    cmdline = " ".join('"%s"' % c if " " in c else c for c in cmd)
    log("spawn under ConPTY: " + cmdline)
    pty = Pty(cmdline)
    sc = Scenario(pty, name)
    deadline = time.time() + timeout
    pos = 0
    seen_done = False
    while time.time() < deadline:
        t = pty.text()
        for m in re.finditer(r"MARK (\w+)(?: port=(\d+))?", t):
            key = m.group(1)
            if key in sc.done: continue
            sc.done.add(key)
            log("saw MARK " + key)
            if key == "DONE": seen_done = True
            else: sc.on_mark(key, m.group(2))
        if seen_done or not pty.alive():
            time.sleep(1.0)
            break
        time.sleep(0.05)
    if not seen_done:
        log("TIMEOUT or early exit: DONE marker not seen; child alive=%s" % pty.alive())
    if pty.alive():
        for _ in range(50):
            if not pty.alive(): break
            time.sleep(0.1)
    if pty.alive():
        k32.TerminateProcess(pty.proc, 1)
    log("child exit code %d" % pty.exit_code())
    if name == "raw":
        print("RAW BYTES:", repr(bytes(pty.raw)[:3000]))
    print("----- TRANSCRIPT (child output through ConPTY, de-duplicated lines) -----")
    seen = set()
    for line in pty.text().split("\n"):
        line = line.rstrip()
        if line and line not in seen:
            seen.add(line); print(line)
    print("----- END TRANSCRIPT -----", flush=True)
    sys.exit(0 if (seen_done or name == 'raw') else 1)

main()
