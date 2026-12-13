namespace aukio_sys;
import src.types.types;
import src.core.state;
import src.io.source;
import src.io.os;

// The Windows backend. There is no thread and no socket yet: the loop waits with `WaitForMultipleObjects` on the
// console input handle (only while a task waits on it), on one one-shot high-resolution waitable timer, armed with
// a relative due time for the exact earliest deadline, on the event that overlapped pipe operations to children
// signal, and on the process handles of children a task waits for. That timer needs Windows 10 version 1803; on older systems
// the backend falls back to a millisecond timeout with `timeBeginPeriod(1)`, which misses the 60 Hz target by a
// small margin. A console stays signalled until its records are read, so the task that waits on it reads them all
// (`aukio::watch_console` explains). Resizes are noticed as a change of the console's window size whenever the loop
// wakes, and every 50 ms while only a resize is awaited.

extern "kernel32" {
    fn memmove_raw(dst: u8&, src: const u8&, n: u64) = "RtlMoveMemory";
    fn GetCurrentProcessId() -> u32;
    fn QueryPerformanceCounter(v: i64&) -> i32;
    fn QueryPerformanceFrequency(v: i64&) -> i32;
    fn CreateWaitableTimerExW(attrs: u64, name: u64, flags: u32, access: u32) -> u64;
    fn SetWaitableTimer(h: u64, due: i64&, period: i32, completion: u64, arg: u64, resume: i32) -> i32;
    fn WaitForMultipleObjects(n: u32, hs: u64[64]&, all: i32, ms: u32) -> u32;
    fn GetStdHandle(n: u32) -> u64;
    fn GetConsoleMode(h: u64, mode: u32&) -> i32;
    fn GetConsoleScreenBufferInfo(h: u64, info: u8[32]&) -> i32;
    fn Sleep(ms: u32);
    // Child processes and their pipes. Memory the system reads or writes after a call returns (an OVERLAPPED and its
    // buffer), or that holds addresses of other memory (a STARTUPINFOEXW, an attribute list, a handle list), lives in
    // the process heap, never in Goose memory, which has no address to take (draft 86): such arguments are addresses
    // (u64), filled and read with RtlMoveMemory.
    fn poke(dst: u64, src: const u8&, n: u64) = "RtlMoveMemory";
    fn poke_u64(dst: u64, src: u64&, n: u64) = "RtlMoveMemory";
    fn poke_u32(dst: u64, src: u32&, n: u64) = "RtlMoveMemory";
    fn poke_u16(dst: u64, src: u16&, n: u64) = "RtlMoveMemory";
    fn peek_u64(dst: u64&, src: u64, n: u64) = "RtlMoveMemory";
    fn peek(dst: u8&, src: u64, n: u64) = "RtlMoveMemory";
    fn GetLastError() -> u32;
    fn SetLastError(e: u32);
    fn GetFullPathNameW(name: u64, n: u32, out: u64, part: u64) -> u32;
    fn GetProcessHeap() -> u64;
    fn HeapAlloc(heap: u64, flags: u32, n: u64) -> u64;
    fn HeapFree(heap: u64, flags: u32, p: u64) -> i32;
    fn CloseHandle(h: u64) -> i32;
    fn CreateEventW(attrs: u64, manual: i32, initial: i32, name: u64) -> u64;
    fn ResetEvent(h: u64) -> i32;
    fn CreateNamedPipeW(name: u64, open_mode: u32, pipe_mode: u32, instances: u32, out_size: u32, in_size: u32, timeout: u32, attrs: u64) -> u64;
    fn CreateFileW(name: u64, access: u32, share: u32, attrs: u64, disposition: u32, flags: u32, template: u64) -> u64;
    fn DeviceIoControl(h: u64, code: u32, input: u64, in_size: u32, output: u8[16384]&, out_size: u32, got: u32&, overlapped: u64) -> i32;
    fn ReadFile(h: u64, buf: u64, n: u32, got: u64, overlapped: u64) -> i32;
    fn WriteFile(h: u64, buf: u64, n: u32, got: u64, overlapped: u64) -> i32;
    fn GetOverlappedResult(h: u64, overlapped: u64, got: u32&, wait: i32) -> i32;
    fn CancelIoEx(h: u64, overlapped: u64) -> i32;
    fn SetHandleInformation(h: u64, mask: u32, flags: u32) -> i32;
    fn GetCurrentProcess() -> u64;
    fn DuplicateHandle(from_process: u64, h: u64, to_process: u64, out: u64&, access: u32, inherit: i32, options: u32) -> i32;
    fn InitializeProcThreadAttributeList(list: u64, count: u32, flags: u32, size: u64&) -> i32;
    fn UpdateProcThreadAttribute(list: u64, flags: u32, attr: u64, value: u64, size: u64, previous: u64, returned: u64) -> i32;
    fn DeleteProcThreadAttributeList(list: u64);
    fn CreateProcessW(app: u64, cmdline: u64, process_attrs: u64, thread_attrs: u64, inherit: i32, flags: u32, env: u64, dir: u64,
                      startup: u64, info: u64) -> i32;
    fn CreateJobObjectW(attrs: u64, name: u64) -> u64;
    fn SetInformationJobObject(job: u64, class: u32, info: u64, n: u32) -> i32;
    fn AssignProcessToJobObject(job: u64, process: u64) -> i32;
    fn TerminateJobObject(job: u64, code: u32) -> i32;
    fn TerminateProcess(process: u64, code: u32) -> i32;
    fn ResumeThread(thread: u64) -> u32;
    fn GetExitCodeProcess(process: u64, code: u32&) -> i32;
    fn WaitForSingleObject(h: u64, ms: u32) -> u32;
    fn MultiByteToWideChar(page: u32, flags: u32, src: const u8&, n: i32, dst: u64, wide: i32) -> i32;
    fn WideCharToMultiByte(page: u32, flags: u32, src: u64, n: i32, dst: u8&, size: i32, default: u64, used: u64) -> i32;
    fn WideCharToMultiByte_size(page: u32, flags: u32, src: u64, n: i32, dst: u64, size: i32, default: u64, used: u64) -> i32 = "WideCharToMultiByte";
    fn GetEnvironmentStringsW() -> u64;
    fn FreeEnvironmentStringsW(strings: u64) -> i32;
    fn lstrlenW(s: u64) -> i32;
    fn GetFileAttributesW(name: u64) -> u32;
    // The file-system primitives (3.18).
    fn CreateDirectoryW(name: u64, attrs: u64) -> i32;
    fn GetFileInformationByHandleEx(h: u64, class: u32, buf: u64, n: u32) -> i32;
    fn SetFileInformationByHandle(h: u64, class: u32, buf: u64, n: u32) -> i32;
    fn LockFileEx(h: u64, flags: u32, reserved: u32, low: u32, high: u32, overlapped: u64) -> i32;
    fn LocalFree(p: u64) -> u64;
    fn GetVolumeInformationByHandleW(h: u64, name: u64, n: u32, serial: u64, most: u64, flags: u32&, fs: u64,
                                     fs_n: u32) -> i32;
}
extern "advapi32" {
    fn OpenProcessToken(process: u64, access: u32, token: u64&) -> i32;
    fn GetTokenInformation(token: u64, class: u32, buf: u64, n: u32, needed: u32&) -> i32;
    fn ConvertSidToStringSidW(sid: u64, text: u64&) -> i32;
    fn ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl: u64, revision: u32, sd: u64&, size: u64) -> i32;
    fn GetSecurityInfo(h: u64, object: u32, info: u32, owner: u64&, group: u64, dacl: u64&, sacl: u64, sd: u64&) -> u32;
}
// Opens relative to a folder handle: `NtCreateFile` with `OBJECT_ATTRIBUTES.RootDirectory` (documented in winternl.h).
extern "ntdll" {
    fn NtCreateFile(h: u64&, access: u32, attrs: u64, status: u64, size: u64, file_attrs: u32, share: u32, disposition: u32,
                    options: u32, ea: u64, ea_size: u32) -> i32;
    fn RtlNtStatusToDosError(status: i32) -> u32;
    // The NTSTATUS behind the calling thread's last Win32 error: tells STATUS_DELETE_PENDING apart from a refusal,
    // which both read as ERROR_ACCESS_DENIED.
    fn RtlGetLastNtStatus() -> i32;
}
extern "winmm" {
    fn timeBeginPeriod(ms: u32) -> u32;
}

let INFINITE: u32 = 4294967295;
// How often a pure resize wait looks at the console's size.
let RESIZE_POLL_NS: i64 = 50000000;

var freq:      i64     = 1;
var timer:     u64     = 0;
var console:   u64     = 0;
var last_size: i64     = 0;
var screen:    u64     = 0;
var handles:   u64[64] = [0; 64];
var info_buf:  u8[32]  = [0; 32];

// The operating system this backend is for.
fn os() -> const u8[:] { return "windows"; }

// The process id, read through the operating system library.
fn process_id() -> i64 { return GetCurrentProcessId(); }

// Monotonic nanoseconds from the performance counter.
fn clock_ns() -> i64 {
    var c: i64 = 0;
    QueryPerformanceCounter(c);
    return (c / freq) * 1000000000 + (c % freq) * 1000000000 / freq;
}

fn u16at(off: i64) -> i64 {
    let lo = info_buf[off] as i64;
    let hi = info_buf[off + 1] as i64;
    return lo | (hi << 8);
}

// The console window's size, packed as width * 65536 + height, plus the buffer's, or 0 without a console.
fn console_size() -> i64 {
    if screen == 0 { return 0; }
    if GetConsoleScreenBufferInfo(screen, info_buf) == 0 { return 0; }
    // CONSOLE_SCREEN_BUFFER_INFO: dwSize (x, y), cursor, attributes, then the window rectangle (left, top, right, bottom).
    let bx = u16at(0);
    let by = u16at(2);
    let w = u16at(14) - u16at(10) + 1;
    let h = u16at(16) - u16at(12) + 1;
    return ((bx * 65536 + by) * 4294967296) + (w * 65536 + h);
}

// Starts the backend: the counter's frequency, the high-resolution timer (or the fallback) and the console handle.
fn init() {
    QueryPerformanceFrequency(freq);
    timer = CreateWaitableTimerExW(0, 0, 2, 2031619);
    if timer == 0 { timeBeginPeriod(1); }
    let h = GetStdHandle(4294967286);
    var mode: u32 = 0;
    if h != 0 && h != 18446744073709551615 && GetConsoleMode(h, mode) != 0 { console = h; }
    // The size comes from the screen buffer, which standard output (not input) names.
    let o = GetStdHandle(4294967285);
    if o != 0 && o != 18446744073709551615 && GetConsoleMode(o, mode) != 0 { screen = o; }
    last_size = console_size();
}

// There is no signal mask on Windows.
fn original_signal_mask(out: u8[128]&) { for i in 128 { out[i] = 0; } }

// ---- sources ----

// File descriptors are a Unix idea: use `watch_console`.
fn source_add(fd: i64, handle: u64) -> i32 { return 3; }
// Nothing to arm: there are no watched descriptors on Windows.
fn source_arm(fd: i64, handle: u64, reading: bool, writing: bool) {}

// Nothing to remove: there are no watched descriptors on Windows.
fn source_remove(fd: i64) {}

// The console input handle, or -1 when standard input is not a console.
fn console_handle() -> i64 {
    if console == 0 { return -1; }
    return console as i64;
}

// Signals are not supported on Windows yet: waiting for one aborts with that message.
fn signal_begin(signo: i32) { aukio::detail_require(false, "aukio::signal: signals are not supported on Windows yet"); }
// A signal wait cannot begin on Windows, so there is none to end.
fn signal_end(signo: i32) {}

// Windows has no window-size signal; `aukio::resized` watches the console instead.
fn resize_signal() -> i32 { return 0; }

// A task starts waiting for a resize: remember the size it is judged against.
fn resize_begin() { last_size = console_size(); }

// A task stopped waiting for a resize: nothing to release.
fn resize_end() {}

// Reports a resize when the console's size differs from the one last seen.
fn check_resize() {
    let size = console_size();
    if size != last_size {
        last_size = size;
        aukio::detail_os_wake_kind(aukio::detail_SOURCE_RESIZE);
    }
}

// ---- waiting ----

// Waits until the clock reads `until` (an absolute reading of `clock_ns`; any reading in the past polls without
// waiting; NO_DEADLINE waits for ever) or until the console reports input, and reports what it found.
fn wait(until: i64) {
    var d: i64 = -1;
    if until != aukio::NO_DEADLINE {
        d = until - clock_ns();
        if d < 0 { d = 0; }
    }
    let console_waits = aukio::detail_waiting_console > 0 && console != 0;
    // With no console wait to wake it, a resize wait looks at the size on a short timer.
    if aukio::detail_waiting_resize > 0 && !console_waits && (d < 0 || d > RESIZE_POLL_NS) { d = RESIZE_POLL_NS; }
    var n:          u32 = 0;
    var console_at: u32 = 99;
    if console_waits {
        handles[0] = console;
        console_at = 0;
        n = 1;
    }
    // A pipe operation or a child that finished before this wait is reported now, without sleeping.
    if scan_pipes() || scan_children() { d = 0; }
    if pipe_ops > 0 {
        handles[n] = pipe_event;
        n += 1;
    }
    var left = false;
    for k in children.len {
        let c = children[k];
        if c.used && c.armed && !c.reported {
            // Room is left for the timer.
            if n < 63 {
                handles[n] = c.process;
                n += 1;
            } else {
                left = true;
            }
        }
    }
    // Children beyond the 64 handles a wait takes are looked at every 10 milliseconds.
    if left && (d < 0 || d > 10000000) { d = 10000000; }
    var ms: u32 = INFINITE;
    if d == 0 {
        ms = 0;
    } else if d > 0 {
        if timer != 0 {
            var due: i64 = 0 - (d / 100);
            if due == 0 { due = -1; }
            SetWaitableTimer(timer, due, 0, 0, 0, 0);
            handles[n] = timer;
            n += 1;
        } else {
            ms = ((d + 999999) / 1000000) as! u32;
        }
    }
    var r: u32 = 258;
    if n == 0 {
        // Nothing to wait on but time: only the fallback gets here with a timeout, a poll with none.
        if ms != 0 && ms != INFINITE { Sleep(ms); }
        if ms == INFINITE { Sleep(1); }
    } else {
        r = WaitForMultipleObjects(n, handles, 0, ms);
    }
    if console_at == 0 && r == 0 { aukio::detail_os_wake_kind(aukio::detail_SOURCE_CONSOLE); }
    scan_pipes();
    scan_children();
    if aukio::detail_waiting_resize > 0 { check_resize(); }
}

// ---- sockets ----
//
// Windows TCP is not implemented yet. The functions exist so that the portable code type-checks against every backend;
// each reports `UNSUPPORTED`, and `aukio::tcp_listen` and `aukio::tcp_socket` return `Err.Unsupported`.

let UNSUPPORTED: i64 = -999;

// The error a failed call reports, by system error code.
fn err_of(e: i32) -> aukio::Err {
    if e == 2 || e == 3 { return aukio::Err.NotFound; }
    if e == 5 { return aukio::Err.PermissionDenied; }
    if e == 109 || e == 232 { return aukio::Err.Closed; }
    if e == 87 { return aukio::Err.Invalid; }
    if e == 4 { return aukio::Err.TooManyFiles; }
    return aukio::Err.Os { e };
}

fn failure(e: i32) -> i64 { return -1000 - (e as i64); }

let AGAIN: i64 = -1;

// Whether `accept` failing with this code concerns one connection rather than the listener: never, until sockets exist.
fn accept_retry(e: i32) -> bool { return false; }

// Not implemented: every socket call reports `UNSUPPORTED`.
fn sock_open(v6: bool) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_listen(fd: i64, v6: bool, ip: u8[16]&, port: i64, backlog: i64, reuse_port: bool) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_connect(fd: i64, v6: bool, ip: u8[16]&, port: i64) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_register(fd: i64, handle: u64) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_unregister(fd: i64) {}

// Not implemented.
fn sock_accept(fd: i64, ip: u8[16]&, port: i64&, v6: bool&) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_recv(fd: i64, buf: u8&, n: i64) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_peek(fd: i64, buf: u8&, n: i64) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_send(fd: i64, buf: const u8&, n: i64) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_shutdown_write(fd: i64) {}

// Not implemented.
fn sock_close(fd: i64) {}

// Not implemented: no connection attempt can have left an error.
fn sock_so_error(fd: i64) -> i32 { return 0; }

// Not implemented.
fn sock_nodelay(fd: i64, on: bool) -> i64 { return UNSUPPORTED; }

// Not implemented.
fn sock_name(fd: i64, peer: bool, ip: u8[16]&, port: i64&, v6: bool&) -> i64 { return UNSUPPORTED; }

// Copies `n` bytes from `src` to `dst`, which may overlap: RtlMoveMemory. Goose has no bulk copy, and a byte loop costs
// about ten instructions a byte (draft 71).
fn copy(dst: u8&, src: const u8&, n: i64) { memmove_raw(dst, src, n as u64); }

// Whether `find` is bound to the C library's memchr. Not on Windows, where `aukio::find_byte` loops.
let HAS_MEMCHR: bool = false;

fn find(base: const u8&, first: u8, start: const u8&, c: u8, n: i64) -> i64 { return -1; }

// ---- child processes ----
//
// A child is started with `CreateProcessW`, suspended, from an extended startup record whose handle list
// (`PROC_THREAD_ATTRIBUTE_HANDLE_LIST`) names the only handles it inherits: its standard handles and its extra pipes.
// It gets a new process group, and no console window unless it shares one of the parent's standard handles
// (`CREATE_NO_WINDOW`), so it cannot write to the parent's console. It is put in a job object of its own that kills
// everything in it when the job's last handle closes, and only then resumed: a grandchild is in the same job, ends
// with it, and ends when this program does, however it ends. Windows has no signals: terminate and kill both end the
// job, with exit code 137, and are reported as the signal Aukio asked for.
//
// Pipes are named pipes: the parent's end overlapped, the child's end an ordinary synchronous handle. Each pipe has
// one operation in flight at most, in heap memory (an OVERLAPPED and a 64 KiB buffer), all signalling one
// manual-reset event. Before and after every wait the event is reset and the operations in flight are looked at
// (`OVERLAPPED.Internal` stops being STATUS_PENDING when one completes); a finished one is reported as readiness, and
// the next read or write call takes its result. A write is accepted once it is in flight, so the next waits for it.
// The same scheme serves sockets once Windows TCP exists.

// Program names on Windows take `\` and `/`, drive letters and PATHEXT.
let WINDOWS_PATHS: bool = true;

let PIPE_BUF:       i64 = 65536;
let STATUS_PENDING: u64 = 259;
let KILL_CODE:      u32 = 137;
let INVALID:        u64 = 18446744073709551615;

struct PipeRec {
    used:    bool = false,
    h:       u64  = 0,
    reading: bool = true,
    // The OVERLAPPED (32 bytes) followed by the buffer, in the heap.
    mem: u64 = 0,
    // An operation is in flight, or finished and not yet taken.
    busy:     bool = false,
    reported: bool = false,
    // Read bytes waiting to be taken: the buffer from `head` to `len`.
    head: i64  = 0,
    len:  i64  = 0,
    eof:  bool = false,
    err:  i32  = 0,
    // The pipe was closed while a write was in flight: close it once that finishes.
    closing: bool = false,
    handle:  u64  = 0,
}

struct ProcRec { used: bool = false, process: u64 = 0, job: u64 = 0, pid: i64 = 0, armed: bool = false, reported: bool = false, handle: u64 = 0 }

var pipes:      PipeRec[>..] = [];
var children:   ProcRec[>..] = [];
var pipe_ops:   i64          = 0;
var pipe_event: u64          = 0;
var pipe_count: i64          = 0;
var heap:       u64          = 0;

fn heap_alloc(n: i64) -> u64 {
    if heap == 0 { heap = GetProcessHeap(); }
    // HEAP_ZERO_MEMORY.
    let p = HeapAlloc(heap, 8, n as u64);
    aukio::detail_require(p != 0, "aukio: out of memory for a child process");
    return p;
}

fn heap_free(p: u64) { if p != 0 { HeapFree(heap, 0, p); } }

fn put64(p: u64, off: i64, v: u64) {
    var x = v;
    poke_u64(p + (off as u64), x, 8);
}

fn put32(p: u64, off: i64, v: u32) {
    var x = v;
    poke_u32(p + (off as u64), x, 4);
}

fn put16(p: u64, off: i64, v: u16) {
    var x = v;
    poke_u16(p + (off as u64), x, 2);
}

fn get64(p: u64, off: i64) -> u64 {
    var x: u64 = 0;
    peek_u64(x, p + (off as u64), 8);
    return x;
}

// `text` as UTF-16 with a NUL after it, in the heap.
fn wide(text: const u8[:]) -> u64 {
    if text.len == 0 { return heap_alloc(2); }
    let n = MultiByteToWideChar(65001, 0, text[0], text.len as i32, 0, 0);
    let p = heap_alloc((n as i64 + 1) * 2);
    MultiByteToWideChar(65001, 0, text[0], text.len as i32, p, n);
    return p;
}

// A unique name for a new pipe.
fn pipe_name(out: u8[>..]&) {
    pipe_count += 1;
    format(out, "\\\\.\\pipe\\aukio-", GetCurrentProcessId(), "-", pipe_count, "-", clock_ns());
}

// Opens a pipe for a child: the parent's end overlapped, the child's end synchronous and not yet inheritable. The
// parent's end is an index into the pipe records; the child's end is its handle. Zero, or the failure.
fn pipe_open(parent_reads: bool, parent_end: i64&, child_end: i64&) -> i64 {
    if pipe_event == 0 {
        pipe_event = CreateEventW(0, 1, 0, 0);
        if pipe_event == 0 { return failure(GetLastError() as i32); }
    }
    var name: u8[>..] = [];
    pipe_name(name);
    let wname = wide(name);
    // PIPE_ACCESS_INBOUND or OUTBOUND, FILE_FLAG_OVERLAPPED, FILE_FLAG_FIRST_PIPE_INSTANCE; byte mode,
    // PIPE_REJECT_REMOTE_CLIENTS; one instance.
    let access: u32 = if parent_reads { 1 } else { 2 };
    let server = CreateNamedPipeW(wname, access | 1073741824 | 524288, 8, 1, PIPE_BUF as u32, PIPE_BUF as u32, 0, 0);
    if server == INVALID {
        let e = GetLastError();
        heap_free(wname);
        return failure(e as i32);
    }
    // The child writes (GENERIC_WRITE and FILE_READ_ATTRIBUTES) or reads (GENERIC_READ and FILE_WRITE_ATTRIBUTES, so
    // it can change the pipe's mode).
    let want: u32 = if parent_reads { 1073741824 | 128 } else { 2147483648 | 256 };
    let client = CreateFileW(wname, want, 0, 0, 3, 0, 0);
    let e = GetLastError();
    heap_free(wname);
    if client == INVALID {
        CloseHandle(server);
        return failure(e as i32);
    }
    var i: i64 = -1;
    for k in pipes.len { if !pipes[k].used { i = k; break; } }
    if i < 0 {
        pipes.push(PipeRec {});
        i = pipes.len - 1;
    }
    pipes[i] = PipeRec { true, server, parent_reads, heap_alloc(32 + PIPE_BUF), false, false, 0, 0, false, 0, false, 0 };
    parent_end = i;
    child_end = client as i64;
    return 0;
}

// The number the child knows an extra pipe by: its inherited handle's value. The pipe is also the child's C runtime
// descriptor `child_fd`.
fn child_number(child_end: i64, child_fd: i32) -> i64 { return child_end; }

// Notes the runtime's handle for the pipe, which the scan of finished operations reports to.
fn pipe_register(fd: i64, handle: u64, reading: bool) -> i64 {
    pipes[fd].handle = handle;
    return 0;
}

// Nothing to undo: a pipe is only looked at while an operation is in flight.
fn pipe_unregister(fd: i64) {}

// Starts an operation on pipe `i`: a read into its buffer, or a write of what is in it.
fn pipe_start(i: i64, n: i64) -> bool {
    let q .= pipes[i];
    for off in 4 { put64(q.mem, off * 8, 0); }
    put64(q.mem, 24, pipe_event);
    let ok = if q.reading { ReadFile(q.h, q.mem + 32, PIPE_BUF as u32, 0, q.mem) } else { WriteFile(q.h, q.mem + 32, n as u32, 0, q.mem) };
    if ok == 0 {
        let e = GetLastError();
        if e != 997 {
            if e == 109 || e == 232 { q.eof = true; } else { q.err = e as i32; }
            return false;
        }
    }
    q.busy = true;
    q.reported = false;
    pipe_ops += 1;
    return true;
}

fn pipe_done(i: i64) -> bool { return get64(pipes[i].mem, 0) != STATUS_PENDING; }

// Takes the result of pipe `i`'s finished operation.
fn pipe_finish(i: i64) {
    let q .= pipes[i];
    var got: u32 = 0;
    let ok = GetOverlappedResult(q.h, q.mem, got, 0);
    q.busy = false;
    pipe_ops -= 1;
    if ok == 0 {
        let e = GetLastError();
        if e == 109 || e == 232 || e == 995 { q.eof = true; } else { q.err = e as i32; }
        return;
    }
    if q.reading {
        q.head = 0;
        q.len = got;
    }
}

// Reports every pipe operation that finished since the last look; closes pipes whose last write finished. Whether
// any was reported.
fn scan_pipes() -> bool {
    if pipe_ops == 0 { return false; }
    ResetEvent(pipe_event);
    var any = false;
    for k in pipes.len {
        if pipes[k].used && pipes[k].busy && !pipes[k].reported && pipe_done(k) {
            if pipes[k].closing {
                pipe_finish(k);
                pipe_free(k);
            } else {
                pipes[k].reported = true;
                any = true;
                aukio::detail_os_event(pipes[k].handle, if pipes[k].reading { aukio::detail_READABLE } else { aukio::detail_WRITABLE });
            }
        }
    }
    return any;
}

// Reads up to `n` bytes: the count (0 at the end), -1 when nothing is there yet, or the failure.
fn pipe_read(fd: i64, buf: u8&, n: i64) -> i64 {
    // A few rounds, as a read can finish with no bytes.
    for attempt in 8 {
        let q .= pipes[fd];
        if q.len > q.head {
            let k = if n < q.len - q.head { n } else { q.len - q.head };
            peek(buf, q.mem + 32 + (q.head as u64), k as u64);
            q.head += k;
            return k;
        }
        if q.busy {
            if !pipe_done(fd) { return AGAIN; }
            pipe_finish(fd);
            continue;
        }
        if q.err != 0 { return failure(q.err); }
        if q.eof { return 0; }
        if pipe_start(fd, 0) && !pipe_done(fd) { return AGAIN; }
    }
    if pipes[fd].busy || pipe_start(fd, 0) { return AGAIN; }
    if pipes[fd].err != 0 { return failure(pipes[fd].err); }
    return 0;
}

// Writes up to 64 KiB of `n` bytes into the pipe's buffer and starts writing them: the count, -1 while the previous
// write is still in flight, or the failure.
fn pipe_write(fd: i64, buf: const u8&, n: i64) -> i64 {
    let q .= pipes[fd];
    if q.busy {
        if !pipe_done(fd) { return AGAIN; }
        pipe_finish(fd);
    }
    if q.err != 0 { return failure(q.err); }
    if q.eof { return failure(232); }
    let k = if n < PIPE_BUF { n } else { PIPE_BUF };
    poke(q.mem + 32, buf, k as u64);
    if !pipe_start(fd, k) {
        if q.eof { return failure(232); }
        return failure(q.err);
    }
    return k;
}

fn pipe_free(i: i64) {
    let q .= pipes[i];
    CloseHandle(q.h);
    heap_free(q.mem);
    q.used = false;
    q.mem = 0;
}

// Closes the parent's end. A read in flight is cancelled; a write in flight finishes first.
fn pipe_close(fd: i64) {
    let q .= pipes[fd];
    if q.busy && !q.reading && !pipe_done(fd) {
        q.closing = true;
        q.reported = false;
        return;
    }
    if q.busy {
        // The OVERLAPPED and buffer stay the kernel's until the operation is no longer pending. The event is shared by
        // every pipe, so waiting on it proves nothing: look at the operation itself until the cancel has finished.
        CancelIoEx(q.h, q.mem);
        while !pipe_done(fd) { Sleep(1); }
        var got: u32 = 0;
        GetOverlappedResult(q.h, q.mem, got, 0);
        q.busy = false;
        pipe_ops -= 1;
    }
    pipe_free(fd);
}

// Closes the parent's copy of a child's end.
fn child_end_close(h: i64) { if h != 0 && h != -1 { CloseHandle(h as u64); } }

// Writes the absolute form of `path` into `out`, from `GetFullPathNameW`, which also drops trailing dots and spaces
// from the last name as the file system does. False when it fails.
fn absolute(path: const u8[:], out: u8[>..]&) -> bool {
    let w = wide(path);
    let n = GetFullPathNameW(w, 0, 0, 0);
    if n == 0 {
        heap_free(w);
        return false;
    }
    let full = heap_alloc((n as i64 + 1) * 2);
    let m = GetFullPathNameW(w, n, full, 0);
    heap_free(w);
    if m == 0 || m >= n {
        heap_free(full);
        return false;
    }
    let size = WideCharToMultiByte_size(65001, 0, full, m as i32, 0, 0, 0, 0);
    let start = out.len;
    for k in size { out.push(0); }
    WideCharToMultiByte(65001, 0, full, m as i32, out[start], size, 0, 0);
    heap_free(full);
    return true;
}

// Whether `path` names a file (not a directory).
fn is_program(path: const u8[:]) -> bool {
    let w = wide(path);
    let a = GetFileAttributesW(w);
    heap_free(w);
    // INVALID_FILE_ATTRIBUTES, FILE_ATTRIBUTE_DIRECTORY.
    return a != 4294967295 && a & 16 == 0;
}

// Appends `arg` to a command line, quoted the way the C runtime splits it back into arguments.
fn quote_arg(out: u8[>..]&, arg: const u8[:]) {
    var plain = arg.len > 0;
    for c in arg { if c == ' ' || c == '\t' || c == '\n' || c == 11 || c == '"' { plain = false; } }
    if plain {
        out.append(arg);
        return;
    }
    out.push('"');
    var slashes = 0;
    for c in arg {
        if c == '\\' {
            slashes += 1;
        } else {
            if c == '"' { for k in slashes + 1 { out.push('\\'); } } else { for k in slashes { out.push('\\'); } }
            slashes = 0;
            out.push(c);
        }
    }
    for k in slashes * 2 { out.push('\\'); }
    out.push('"');
}

fn lower(c: u8) -> u8 { return if c >= 'A' && c <= 'Z' { c + 32 } else { c }; }

// Whether the environment entry `entry` ("NAME=value") is for `name`, ignoring ASCII case as Windows does.
fn entry_is(entry: const u8[:], name: const u8[:]) -> bool {
    if entry.len <= name.len || entry[name.len] != '=' { return false; }
    for k in name.len { if lower(entry[k]) != lower(name[k]) { return false; } }
    return true;
}

// Whether entry `a` sorts before entry `b`: by name (up to the first `=` after the first byte), ignoring ASCII case.
fn env_less(a: const u8[:], b: const u8[:]) -> bool {
    var na = 1;
    while na < a.len && a[na] != '=' { na += 1; }
    var nb = 1;
    while nb < b.len && b[nb] != '=' { nb += 1; }
    var k = 0;
    while k < na && k < nb {
        var x = a[k];
        var y = b[k];
        if x >= 'a' && x <= 'z' { x -= 32; }
        if y >= 'a' && y <= 'z' { y -= 32; }
        if x != y { return x < y; }
        k += 1;
    }
    return na < nb;
}

// The environment strings for the child: the parent's with the command's changes, as UTF-16 in the heap.
fn env_block(bytes: const u8[:]) -> u64 {
    // The parent's strings as UTF-8, entries separated by NUL.
    var text: u8[>..] = [];
    let strings = GetEnvironmentStringsW();
    if strings != 0 {
        var units = 0;
        loop {
            let n = lstrlenW(strings + ((units * 2) as u64)) as i64;
            if n == 0 { break; }
            units += n + 1;
        }
        if units > 0 {
            let size = WideCharToMultiByte_size(65001, 0, strings, units as i32, 0, 0, 0, 0);
            for k in size { text.push(0); }
            WideCharToMultiByte(65001, 0, strings, units as i32, text[0], size, 0, 0);
        }
        FreeEnvironmentStringsW(strings);
    }
    // Each entry's place in `text`, and whether it stays; set entries are added at the end.
    var starts: i64[>..]  = [];
    var ends:   i64[>..]  = [];
    var keep:   bool[>..] = [];
    var from = 0;
    for k in text.len {
        if text[k] == 0 {
            starts.push(from);
            ends.push(k);
            keep.push(true);
            from = k + 1;
        }
    }
    var at = 0;
    var tag: u8 = 0;
    var a = 0;
    var b = 0;
    var name_from = 0;
    var name_to = 0;
    loop {
        at = aukio::detail_cmd_next(bytes, at, tag, a, b);
        if at < 0 { break; }
        if tag == aukio::detail_TAG_CLEAR {
            for k in keep.len { keep[k] = false; }
        } else if tag == aukio::detail_TAG_SET || tag == aukio::detail_TAG_REMOVE {
            for k in keep.len { if keep[k] && entry_is(text[starts[k]..ends[k]], bytes[a..b]) { keep[k] = false; } }
            name_from = a;
            name_to = b;
        } else if tag == aukio::detail_TAG_VALUE {
            starts.push(text.len);
            text.append(bytes[name_from..name_to]);
            text.push('=');
            text.append(bytes[a..b]);
            ends.push(text.len);
            text.push(0);
            keep.push(true);
        }
    }
    // The block is sorted by name, ignoring case, as Windows documents it must be.
    var order: i64[>..] = [];
    for k in keep.len {
        if keep[k] {
            order.push(k);
            var j = order.len - 1;
            while j > 0 && env_less(text[starts[k]..ends[k]], text[starts[order[j - 1]]..ends[order[j - 1]]]) {
                order[j] = order[j - 1];
                j -= 1;
            }
            order[j] = k;
        }
    }
    var out: u8[>..] = [];
    for k in order {
        out.append(text[starts[k]..ends[k]]);
        out.push(0);
    }
    if out.len == 0 { out.push(0); }
    out.push(0);
    let n = MultiByteToWideChar(65001, 0, out[0], out.len as i32, 0, 0);
    let p = heap_alloc((n as i64 + 1) * 2);
    MultiByteToWideChar(65001, 0, out[0], out.len as i32, p, n);
    return p;
}

// A handle to the null device the child can inherit.
fn null_handle() -> u64 {
    let w = wide("NUL");
    // GENERIC_READ | GENERIC_WRITE, shared for reading and writing, OPEN_EXISTING.
    let h = CreateFileW(w, 2147483648 | 1073741824, 3, 0, 3, 0, 0);
    heap_free(w);
    return h;
}

// Starts a child running the program at `path` (NUL-terminated) with the command's arguments, environment changes and
// directory, its handles set up from `maps`. Fills in the backend's child index and the process id. Zero, or the
// failure.
fn spawn(bytes: const u8[:], path: const u8[:], maps: const aukio::detail_Map[:], sys: i64&, pid: i64&) -> i64 {
    var line: u8[>..] = [];
    var at = 0;
    var tag: u8 = 0;
    var from = 0;
    var to = 0;
    var envs = false;
    var dir: u64 = 0;
    loop {
        at = aukio::detail_cmd_next(bytes, at, tag, from, to);
        if at < 0 { break; }
        if tag == aukio::detail_TAG_PROGRAM || tag == aukio::detail_TAG_ARG {
            if line.len > 0 { line.push(' '); }
            quote_arg(line, bytes[from..to]);
        }
        if tag == aukio::detail_TAG_SET || tag == aukio::detail_TAG_REMOVE || tag == aukio::detail_TAG_CLEAR { envs = true; }
        if tag == aukio::detail_TAG_DIR {
            if dir != 0 { heap_free(dir); }
            dir = wide(bytes[from..to]);
        }
    }
    let cmdline = wide(line);
    let app = wide(path[..path.len - 1]);
    let env = if envs { env_block(bytes) } else { 0 };

    // The child's handles, by its descriptor number: pipe ends, the null device, or the parent's own.
    var top: i64 = 2;
    for m in maps { if m.child_fd > top { top = m.child_fd; } }
    var by_fd: u64[>..] = [];
    var kinds: u8[>..]  = [];
    for k in top + 1 {
        by_fd.push(INVALID);
        kinds.push(0);
    }
    var made: u64[>..] = [];
    var inherits_console = false;
    let me = GetCurrentProcess();
    for m in maps {
        var h: u64 = INVALID;
        // FOPEN | FPIPE for pipes, FOPEN | FDEV for devices.
        var kind: u8 = 9;
        if m.mode == 1 {
            h = m.end as u64;
        } else {
            var parent: u64 = 0;
            if m.mode == 2 { parent = GetStdHandle((4294967286 - (m.child_fd as u64)) as u32); }
            if parent != 0 && parent != INVALID {
                var dup: u64 = 0;
                // DUPLICATE_SAME_ACCESS.
                if DuplicateHandle(me, parent, me, dup, 0, 0, 2) != 0 {
                    h = dup;
                    made.push(dup);
                    var mode: u32 = 0;
                    if GetConsoleMode(parent, mode) != 0 { inherits_console = true; }
                    kind = 65;
                }
            }
            if h == INVALID {
                h = null_handle();
                if h != INVALID { made.push(h); }
                kind = 65;
            }
        }
        by_fd[m.child_fd] = h;
        kinds[m.child_fd] = kind;
    }
    // The handle list names each handle once.
    var list: u64[>..] = [];
    for h in by_fd {
        if h == INVALID { continue; }
        var seen = false;
        for g in list { if g == h { seen = true; } }
        if !seen { list.push(h); }
    }
    for h in list { SetHandleInformation(h, 1, 1); }

    // STARTUPINFOEXW: cb, dwFlags = STARTF_USESTDHANDLES, the C runtime's descriptor table (only when there are
    // descriptors beyond the standard three), the standard handles and the attribute list.
    let si = heap_alloc(112);
    put32(si, 0, 112);
    put32(si, 60, 256);
    var crt: u64 = 0;
    if top > 2 {
        let count = top + 1;
        let size = 4 + count + count * 8;
        crt = heap_alloc(size);
        put32(crt, 0, count as u32);
        for k in count {
            var flag: u8 = if by_fd[k] == INVALID { 0 } else { kinds[k] };
            poke(crt + 4 + (k as u64), flag, 1);
            put64(crt, 4 + count + k * 8, by_fd[k]);
        }
        put16(si, 66, size as u16);
        put64(si, 72, crt);
    }
    put64(si, 80, by_fd[0]);
    put64(si, 88, by_fd[1]);
    put64(si, 96, by_fd[2]);
    var attr_size: u64 = 0;
    InitializeProcThreadAttributeList(0, 1, 0, attr_size);
    let attrs = heap_alloc(attr_size as i64);
    let handle_list = heap_alloc(list.len * 8 + 8);
    for k in list.len { put64(handle_list, k * 8, list[k]); }
    var result: i64 = 0;
    if InitializeProcThreadAttributeList(attrs, 1, 0, attr_size) == 0 ||
       UpdateProcThreadAttribute(attrs, 0, 131074, handle_list, (list.len * 8) as u64, 0, 0) == 0 {
        result = failure(GetLastError() as i32);
    } else {
        put64(si, 104, attrs);
        let info = heap_alloc(24);
        // CREATE_SUSPENDED | CREATE_NEW_PROCESS_GROUP | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT, and
        // CREATE_NO_WINDOW unless the child shares the parent's console.
        var flags: u32 = 4 | 512 | 1024 | 524288;
        if !inherits_console { flags = flags | 134217728; }
        if CreateProcessW(app, cmdline, 0, 0, 1, flags, env, dir, si, info) == 0 {
            result = failure(GetLastError() as i32);
        } else {
            let process = get64(info, 0);
            let thread = get64(info, 8);
            var id: u64 = 0;
            peek_u64(id, info + 16, 4);
            let job = make_job(process);
            if job == 0 {
                // Without a job nothing could end what the child starts: end the suspended child and fail.
                result = failure(GetLastError() as i32);
                TerminateProcess(process, KILL_CODE);
                CloseHandle(thread);
                CloseHandle(process);
            } else {
                ResumeThread(thread);
                CloseHandle(thread);
                var i: i64 = -1;
                for k in children.len { if !children[k].used { i = k; break; } }
                if i < 0 {
                    children.push(ProcRec {});
                    i = children.len - 1;
                }
                children[i] = ProcRec { true, process, job, id as i64, false, false, 0 };
                sys = i;
                pid = id as i64;
            }
        }
        heap_free(info);
        DeleteProcThreadAttributeList(attrs);
    }
    for h in list { SetHandleInformation(h, 1, 0); }
    for h in made { CloseHandle(h); }
    heap_free(handle_list);
    heap_free(attrs);
    heap_free(si);
    heap_free(crt);
    heap_free(cmdline);
    heap_free(app);
    heap_free(env);
    heap_free(dir);
    return result;
}

// A job object holding `process`, which kills everything in it when its last handle closes. 0 when the system refuses
// one: `spawn` then ends the suspended child and fails, since nothing could end what it starts.
fn make_job(process: u64) -> u64 {
    let job = CreateJobObjectW(0, 0);
    if job == 0 { return 0; }
    // JOBOBJECT_EXTENDED_LIMIT_INFORMATION, LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE.
    let info = heap_alloc(144);
    put32(info, 16, 8192);
    let ok = SetInformationJobObject(job, 9, info, 144) != 0 && AssignProcessToJobObject(job, process) != 0;
    let e = GetLastError();
    heap_free(info);
    if !ok {
        CloseHandle(job);
        SetLastError(e);
        return 0;
    }
    return job;
}

// A task waits for child `i` to end: its process handle joins the next waits.
fn proc_arm(i: i64, handle: u64) {
    let c .= children[i];
    c.handle = handle;
    c.armed = true;
    c.reported = false;
}

// The wait for child `i` ended: its handle leaves the waits.
fn proc_disarm(i: i64) { children[i].armed = false; }

// Reports every armed child that has ended. Whether any was reported.
fn scan_children() -> bool {
    var any = false;
    for k in children.len {
        let c .= children[k];
        if c.used && c.armed && !c.reported && WaitForSingleObject(c.process, 0) == 0 {
            c.reported = true;
            any = true;
            aukio::detail_os_event(c.handle, aukio::detail_READABLE);
        }
    }
    return any;
}

// Whether child `i` has ended. When it has, whatever is left in its job is ended and its exit code filled in (or the
// signal Aukio asked for, when Aukio ended it): 1. 0 while it runs.
fn proc_poll(i: i64, asked: i32, code: i32&, signal: i32&) -> i64 {
    let c .= children[i];
    if WaitForSingleObject(c.process, 0) != 0 { return 0; }
    if c.job != 0 { TerminateJobObject(c.job, KILL_CODE); }
    var exit: u32 = 0;
    GetExitCodeProcess(c.process, exit);
    if asked != 0 && exit == KILL_CODE {
        code = -1;
        signal = asked;
    } else {
        code = exit as! i32;
        signal = 0;
    }
    return 1;
}

// Ends child `i` and everything in its job: Windows has no gentler request.
fn proc_signal(i: i64, sig: i32) -> i64 {
    let c .= children[i];
    let ok = if c.job != 0 { TerminateJobObject(c.job, KILL_CODE) } else { TerminateProcess(c.process, KILL_CODE) };
    if ok == 0 && WaitForSingleObject(c.process, 0) != 0 { return failure(GetLastError() as i32); }
    return 0;
}

// Forgets child `i`: closing its job ends whatever still runs in it.
fn proc_release(i: i64, reaped: bool) {
    let c .= children[i];
    if c.job != 0 { CloseHandle(c.job); }
    CloseHandle(c.process);
    c.used = false;
    c.armed = false;
}

// Windows keeps no zombies: nothing to reap.
fn reap_orphans() {}

// ---- file system (3.18) ----
//
// The primitives under `aukio::path_kind`, `aukio::create_private_dir`, `aukio::remove_tree`, `aukio::try_lock_file`
// and `aukio::remove_locked_file`. Below a removal's root every entry is opened relative to its folder's handle with `NtCreateFile` (`RootDirectory`
// set, `FILE_OPEN_REPARSE_POINT`), so no path is parsed again and no reparse point (symbolic link, junction, mount
// point) is ever followed; what to do with an entry is decided from that handle, and it is deleted through the handle
// (`FileDispositionInfoEx` with POSIX semantics, `FileDispositionInfo` where that is missing). Paths given by the
// caller are made absolute and prefixed with `\\?\`, so long paths, reserved names (`NUL`, `CON`) and trailing dots
// and spaces in the last component reach the file system unchanged.

let FILE_ATTRIBUTE_DIRECTORY: u32 = 16;
let FILE_ATTRIBUTE_REPARSE:   u32 = 1024;
let FILE_ATTRIBUTE_DEVICE:    u32 = 64;
// DELETE | FILE_READ_ATTRIBUTES | SYNCHRONIZE, and FILE_LIST_DIRECTORY.
let ACCESS_ENTRY: u32 = 65536 | 128 | 1048576;
let ACCESS_LIST:  u32 = 1;
// FILE_OPEN_REPARSE_POINT | FILE_SYNCHRONOUS_IO_NONALERT | FILE_OPEN_FOR_BACKUP_INTENT.
let OPEN_ENTRY: u32 = 2097152 | 32 | 16384;
// The directory-listing buffer, made once: one read returns at most this many bytes of records.
var listing: u64 = 0;
let LISTING: i64 = 4096;

// Whether the file-system calls can run here: always on Windows.
fn fs_ready() -> bool { return true; }

// `text` (UTF-8) as UTF-16 code units, little-endian bytes, appended to `out`.
fn utf16_bytes(text: const u8[:], out: u8[>..]&) {
    if text.len == 0 { return; }
    let n = MultiByteToWideChar(65001, 0, text[0], text.len as i32, 0, 0);
    let p = heap_alloc((n as i64 + 1) * 2);
    MultiByteToWideChar(65001, 0, text[0], text.len as i32, p, n);
    let start = out.len;
    for k in (n as i64) * 2 { out.push(0); }
    peek(out[start], p, (n as u64) * 2);
    heap_free(p);
}

// UTF-16 bytes as a NUL-terminated string in the heap.
fn heap_wide(bytes: const u8[:]) -> u64 {
    let p = heap_alloc(bytes.len + 2);
    if bytes.len > 0 { poke(p, bytes[0], bytes.len as u64); }
    return p;
}

fn is_sep(b: u8) -> bool { return b == '\\' || b == '/'; }

// Whether `c` separates path components: `\\` or `/`.
fn fs_sep(c: u8) -> bool { return is_sep(c); }

// The absolute `\\?\` form of folder `dir` (UTF-8; empty means the current folder), as UTF-16 bytes with a backslash
// at the end, appended to `out`: false when it cannot be made.
fn long_dir(dir: const u8[:], out: u8[>..]&) -> bool {
    var d: u8[>..] = [];
    if dir.len == 0 { d.push('.'); } else { d.append(dir); }
    let w = wide(d);
    let n = GetFullPathNameW(w, 0, 0, 0);
    if n == 0 {
        heap_free(w);
        return false;
    }
    let full = heap_alloc((n as i64 + 1) * 2);
    let m = GetFullPathNameW(w, n, full, 0);
    heap_free(w);
    if m == 0 || m >= n {
        heap_free(full);
        return false;
    }
    var f: u8[>..] = [];
    for k in (m as i64) * 2 { f.push(0); }
    peek(f[0], full, (m as u64) * 2);
    heap_free(full);
    // Already `\\?\` or `\\.\`: as it is. UNC (`\\server\share`): `\\?\UNC\server\share`. Else `\\?\` before it.
    let unc = m >= 2 && f[0] == '\\' && f[2] == '\\';
    let device = m >= 4 && unc && (f[4] == '?' || f[4] == '.') && f[6] == '\\';
    if device {
        out.append(f);
    } else if unc {
        utf16_bytes("\\\\?\\UNC", out);
        out.append(f[2..]);
    } else {
        utf16_bytes("\\\\?\\", out);
        out.append(f);
    }
    let l = out.len;
    if l < 2 || !(out[l - 2] == '\\' && out[l - 1] == 0) {
        out.push('\\');
        out.push(0);
    }
    return true;
}

// Splits `path` into its folder and last component (trailing separators ignored): false when there is no last
// component, or it is `.` or `..`.
fn split(path: const u8[:], dir: u8[>..]&, base: u8[>..]&) -> bool {
    var end = path.len;
    while end > 0 && is_sep(path[end - 1]) { end -= 1; }
    var cut = end;
    while cut > 0 && !is_sep(path[cut - 1]) && path[cut - 1] != ':' { cut -= 1; }
    let b = path[cut..end];
    if b.len == 0 || (b.len == 1 && b[0] == '.') || (b.len == 2 && b[0] == '.' && b[1] == '.') { return false; }
    // The folder keeps its separator only when it is a root (`\`, `C:\`) or a drive (`C:`).
    var d = cut;
    if d > 0 && is_sep(path[d - 1]) && d > 1 && path[d - 2] != ':' { d -= 1; }
    dir.append(path[..d]);
    base.append(b);
    return true;
}

// The whole `\\?\` path of `path` in the heap, NUL-terminated, or 0. A root (`aukio::detail_win_root`) keeps its
// trailing backslash.
fn long_path(path: const u8[:]) -> u64 {
    var dir:  u8[>..] = [];
    var base: u8[>..] = [];
    var all:  u8[>..] = [];
    if aukio::detail_win_root(path) {
        // A root keeps its trailing backslash (`long_dir` ends with one): without it `\\?\C:` and
        // `\\?\Volume{...}` name the volume device, and a share is not its root folder.
        if !long_dir(path, all) { return 0; }
    } else if split(path, dir, base) {
        if !long_dir(dir, all) { return 0; }
        utf16_bytes(base, all);
    } else {
        // A path with no last component (`C:`, `\\?\C:`) may still resolve to a root (`C:` when that drive's current
        // folder is its root): kept as `long_dir` ends it, with its separator, as above; anything else drops it.
        if !long_dir(path, all) { return 0; }
        if !aukio::detail_win_root_wide(all[..]) { all.resize(all.len - 2); }
    }
    return heap_wide(all);
}

// The protected access list that grants full control to the current user's account only (`D:P(A;<inherit>;FA;;;<user
// SID>)`), as SECURITY_ATTRIBUTES in the heap with a handle that is not inherited; `sd` gets the descriptor to free
// with `LocalFree`. 0 when it cannot be made. `folder` adds inheritance to files and folders created inside.
fn private_attrs(folder: bool, sd: u64&) -> u64 {
    var token: u64 = 0;
    // TOKEN_QUERY.
    if OpenProcessToken(GetCurrentProcess(), 8, token) == 0 { return 0; }
    var need: u32 = 0;
    // TokenUser.
    GetTokenInformation(token, 1, 0, 0, need);
    let info = heap_alloc(need as i64 + 16);
    let ok = GetTokenInformation(token, 1, info, need, need) != 0;
    CloseHandle(token);
    var sid_text: u64 = 0;
    if !ok || ConvertSidToStringSidW(get64(info, 0), sid_text) == 0 {
        heap_free(info);
        return 0;
    }
    heap_free(info);
    var sddl: u8[>..] = [];
    utf16_bytes(if folder { "D:P(A;OICI;FA;;;" } else { "D:P(A;;FA;;;" }, sddl);
    let units = lstrlenW(sid_text) as i64;
    let start = sddl.len;
    for k in units * 2 { sddl.push(0); }
    peek(sddl[start], sid_text, (units as u64) * 2);
    LocalFree(sid_text);
    utf16_bytes(")", sddl);
    let text = heap_wide(sddl);
    // SDDL_REVISION_1.
    let made = ConvertStringSecurityDescriptorToSecurityDescriptorW(text, 1, sd, 0) != 0;
    heap_free(text);
    if !made { return 0; }
    let sa = heap_alloc(24);
    put32(sa, 0, 24);
    put64(sa, 8, sd);
    return sa;
}

fn get32(p: u64, off: i64) -> u32 {
    var b: u8[4] = [0; 4];
    peek(b[0], p + (off as u64), 4);
    let lo: u32 = b[0];
    return lo | ((b[1] as u32) << 8) | ((b[2] as u32) << 16) | ((b[3] as u32) << 24);
}

// The attributes of an open handle (FileAttributeTagInfo), or 0xFFFFFFFF.
fn handle_attrs(h: u64) -> u32 {
    let b = heap_alloc(8);
    var a: u32 = 4294967295;
    if GetFileInformationByHandleEx(h, 9, b, 8) != 0 { a = get32(b, 0); }
    heap_free(b);
    return a;
}

// The kind of what is at `path`, not following a final reparse point: 0 nothing (file or path not found), 1 to 4 as
// `kind_of`, or the failure.
fn fs_kind(path: const u8[:]) -> i64 {
    let w = long_path(path);
    if w == 0 { return failure(GetLastError() as i32); }
    let a = GetFileAttributesW(w);
    let e = GetLastError();
    heap_free(w);
    if a == 4294967295 {
        if e == 2 || e == 3 { return 0; }
        return failure(e as i32);
    }
    if a & FILE_ATTRIBUTE_REPARSE != 0 { return 3; }
    if a & FILE_ATTRIBUTE_DIRECTORY != 0 { return 2; }
    if a & FILE_ATTRIBUTE_DEVICE != 0 { return 4; }
    return 1;
}

// The binary SID at address `p`, appended to `out`; false for no SID.
fn sid_bytes(p: u64, out: u8[>..]&) -> bool {
    if p == 0 { return false; }
    var head: u8[8] = [0; 8];
    peek(head[0], p, 8);
    let n = 8 + 4 * (head[1] as i64);
    let start = out.len;
    for k in n { out.push(0); }
    peek(out[start], p, n as u64);
    return true;
}

// The SIDs of the process's token that own what it creates, appended to `out`: its user (TokenUser) and its default
// owner (TokenOwner, the Administrators group for an elevated administrator). False when they cannot be read.
fn token_sids(out: u8[>..]&) -> bool {
    var token: u64 = 0;
    // TOKEN_QUERY.
    if OpenProcessToken(GetCurrentProcess(), 8, token) == 0 { return false; }
    var ok = true;
    for class in 2 {
        var need: u32 = 0;
        let c: u32 = if class == 0 { 1 } else { 4 };
        GetTokenInformation(token, c, 0, 0, need);
        let info = heap_alloc(need as i64 + 16);
        if GetTokenInformation(token, c, info, need, need) == 0 || !sid_bytes(get64(info, 0), out) { ok = false; }
        heap_free(info);
    }
    CloseHandle(token);
    return ok;
}

// Who may change what is at `path` (`aukio::path_owner`): the kind code times 16 plus the ownership code (0 private,
// 1 shared, 2 another owner, 3 unknown, 4 the system's, 5 the system's and shared), plus 8 for a sticky folder, 0 when
// nothing is there, or the failure. The entry is opened without following a reparse point, with READ_CONTROL only, and
// its owner and access list are read from that handle (`GetSecurityInfo`); the list is judged by
// `aukio::detail_acl_bytes` and `aukio::detail_acl_sticky`.
fn fs_owner(path: const u8[:]) -> i64 {
    let w = long_path(path);
    if w == 0 { return failure(GetLastError() as i32); }
    // READ_CONTROL | FILE_READ_ATTRIBUTES, share all, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS |
    // FILE_FLAG_OPEN_REPARSE_POINT.
    let h = CreateFileW(w, 131072 | 128, 7, 0, 3, 33554432 | 2097152, 0);
    let e = GetLastError();
    heap_free(w);
    if h == 18446744073709551615 {
        if e == 2 || e == 3 { return 0; }
        return failure(e as i32);
    }
    let a = handle_attrs(h);
    if a == 4294967295 {
        let f = GetLastError();
        CloseHandle(h);
        return failure(f as i32);
    }
    var kind: i64 = 1;
    if a & FILE_ATTRIBUTE_REPARSE != 0 {
        kind = 3;
    } else if a & FILE_ATTRIBUTE_DIRECTORY != 0 {
        kind = 2;
    } else if a & FILE_ATTRIBUTE_DEVICE != 0 {
        kind = 4;
    }
    // FILE_PERSISTENT_ACLS: a volume that keeps access lists (not FAT or exFAT).
    var volume: u32 = 0;
    if kind == 3 || GetVolumeInformationByHandleW(h, 0, 0, 0, 0, volume, 0, 0) == 0 || volume & 8 == 0 {
        CloseHandle(h);
        return kind * 16 + aukio::detail_OWN_UNKNOWN;
    }
    var owner: u64 = 0;
    var dacl:  u64 = 0;
    var sd:    u64 = 0;
    // SE_FILE_OBJECT; OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION.
    let got = GetSecurityInfo(h, 1, 1 | 4, owner, 0, dacl, 0, sd);
    CloseHandle(h);
    if got != 0 { return failure(got as i32); }
    var own = aukio::detail_OWN_PRIVATE;
    var sticky = false;
    var mine:   u8[>..] = [];
    var theirs: u8[>..] = [];
    if !token_sids(mine) || !sid_bytes(owner, theirs) {
        own = aukio::detail_OWN_UNKNOWN;
    } else {
        let me = aukio::detail_sid_in(theirs[..], mine[..]);
        if !me && !aukio::detail_sid_system(theirs[..]) {
            own = aukio::detail_OWN_OTHER;
        } else {
            // The same test for the caller's own and for the system's.
            var verdict = aukio::detail_OWN_SHARED;
            if dacl != 0 {
                var head: u8[8] = [0; 8];
                peek(head[0], dacl, 8);
                let size: i64 = head[2] | ((head[3] as i64) << 8);
                var acl: u8[>..] = [];
                for k in size { acl.push(0); }
                if size >= 8 { peek(acl[0], dacl, size as u64); }
                verdict = aukio::detail_acl_bytes(acl[..], mine[..]);
                sticky = kind == 2 && verdict == aukio::detail_OWN_SHARED && aukio::detail_acl_sticky(acl[..], mine[..]);
            }
            // A NULL access list (dacl 0) grants everyone everything: shared, never sticky.
            own = if me { verdict } else { aukio::detail_system(verdict) };
        }
    }
    LocalFree(sd);
    return kind * 16 + own + (if sticky { aukio::detail_OWN_STICKY } else { 0 });
}

// What FSCTL_GET_REPARSE_POINT reads: MAXIMUM_REPARSE_DATA_BUFFER_SIZE bytes at most.
var reparse_buf: u8[16384] = [0; 16384];

// The target of the reparse point at `path` (`aukio::read_link`), appended to `out`: 0, NOT_LINK (no reparse point
// there), GONE (nothing there), LINK_UNSUP (a reparse point that is not a symbolic link or junction, or not in the
// form `aukio::detail_reparse_target` reads), or the failure. The entry is opened without following it, with
// FILE_READ_ATTRIBUTES only, and its data read with FSCTL_GET_REPARSE_POINT.
fn fs_read_link(path: const u8[:], out: u8[>..]&) -> i64 {
    let w = long_path(path);
    if w == 0 { return failure(GetLastError() as i32); }
    // FILE_READ_ATTRIBUTES, share all, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT.
    let h = CreateFileW(w, 128, 7, 0, 3, 33554432 | 2097152, 0);
    let e = GetLastError();
    heap_free(w);
    if h == 18446744073709551615 {
        if e == 2 || e == 3 { return aukio::detail_FS_GONE; }
        return failure(e as i32);
    }
    let a = handle_attrs(h);
    if a == 4294967295 {
        let f = GetLastError();
        CloseHandle(h);
        return failure(f as i32);
    }
    if a & FILE_ATTRIBUTE_REPARSE == 0 {
        CloseHandle(h);
        return aukio::detail_FS_NOT_LINK;
    }
    var got: u32 = 0;
    // FSCTL_GET_REPARSE_POINT.
    let ok = DeviceIoControl(h, 589992, 0, 0, reparse_buf, 16384, got, 0) != 0;
    let f = GetLastError();
    CloseHandle(h);
    if !ok { return failure(f as i32); }
    return aukio::detail_reparse_target(reparse_buf[..got as i64], out);
}

// Opens the folder at `path` for listing, without following a reparse point: the handle, NOT_FOLDER (a reparse point,
// a file or anything else), GONE (nothing there), or the failure.
fn fs_open_folder(path: const u8[:]) -> i64 {
    let w = long_path(path);
    if w == 0 { return failure(GetLastError() as i32); }
    // FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES | SYNCHRONIZE, share all, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS |
    // FILE_FLAG_OPEN_REPARSE_POINT.
    let h = CreateFileW(w, 1 | 128 | 1048576, 7, 0, 3, 33554432 | 2097152, 0);
    let e = GetLastError();
    heap_free(w);
    if h == 18446744073709551615 {
        if e == 2 || e == 3 { return aukio::detail_FS_GONE; }
        return failure(e as i32);
    }
    let a = handle_attrs(h);
    if a == 4294967295 || a & FILE_ATTRIBUTE_REPARSE != 0 || a & FILE_ATTRIBUTE_DIRECTORY == 0 {
        CloseHandle(h);
        return aukio::detail_FS_NOT_FOLDER;
    }
    return h as i64;
}

// Creates one folder with the owner-only access list and checks it (`fs_private_check`): 0, the system's code
// (positive) when something was already there, or the failure.
fn fs_private_dir(path: const u8[:]) -> i64 {
    var sd: u64 = 0;
    let sa = private_attrs(true, sd);
    if sa == 0 { return failure(GetLastError() as i32); }
    let w = long_path(path);
    var r: i64 = 0;
    if w == 0 {
        r = failure(GetLastError() as i32);
    } else if CreateDirectoryW(w, sa) == 0 {
        let e = GetLastError();
        r = if e == 183 || e == 80 { e } else { failure(e as i32) };
    }
    heap_free(w);
    heap_free(sa);
    LocalFree(sd);
    if r != 0 { return r; }
    return fs_private_check(path);
}

// Checks that what is at `path` now is a folder (not a reparse point) with an empty listing, so a folder of the
// user's that someone swapped in after `CreateDirectoryW`, with content, is refused (ERROR_DIRECTORY for something
// else, ERROR_DIR_NOT_EMPTY for content). The access list is the one the folder was created with and is not
// checked again. 0 or the failure.
fn fs_private_check(path: const u8[:]) -> i64 {
    let w = long_path(path);
    if w == 0 { return failure(GetLastError() as i32); }
    // FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES | SYNCHRONIZE, share all, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS |
    // FILE_FLAG_OPEN_REPARSE_POINT.
    let h = CreateFileW(w, 1 | 128 | 1048576, 7, 0, 3, 33554432 | 2097152, 0);
    let e = GetLastError();
    heap_free(w);
    if h == 18446744073709551615 { return failure(e as i32); }
    let a = handle_attrs(h);
    var r: i64 = 0;
    if a == 4294967295 || a & FILE_ATTRIBUTE_REPARSE != 0 || a & FILE_ATTRIBUTE_DIRECTORY == 0 { r = failure(267); }
    if r == 0 {
        var names:  u8[>..]  = [];
        var bounds: i64[>..] = [];
        var restart = true;
        loop {
            let l = fs_list(h as i64, restart, names, bounds);
            restart = false;
            if l < 0 {
                r = l;
                break;
            }
            if bounds.len > 0 {
                r = failure(145);
                break;
            }
            if l == 0 { break; }
        }
    }
    CloseHandle(h);
    return r;
}

// The volume serial number and 128-bit file id of open handle `h` (FileIdInfo, Windows 8) into `id`: false when they
// cannot be read.
fn file_id(h: u64, id: u8[24]&) -> bool {
    let b = heap_alloc(24);
    let ok = GetFileInformationByHandleEx(h, 18, b, 24) != 0;
    if ok { peek(id[0], b, 24); }
    heap_free(b);
    return ok;
}

// Whether the last failed call in this thread failed because the file is being deleted (STATUS_DELETE_PENDING): its
// name is still there until the handle that is deleting it closes, and opens fail meanwhile.
fn delete_pending() -> bool { return RtlGetLastNtStatus() == -1073741738; }

// Whether the last failed call in this thread failed because its handle's file or folder was deleted meanwhile, by
// this process or another (STATUS_DELETE_PENDING, or STATUS_FILE_DELETED once it is gone).
fn handle_gone() -> bool {
    let s = RtlGetLastNtStatus();
    return s == -1073741738 || s == -1073741533;
}

// The volume and file id of what `path` names, not following a reparse point there, into `id`: 0, GONE when nothing is
// there or it is being deleted, or the failure.
fn path_id(path: const u8[:], id: u8[24]&) -> i64 {
    let w = long_path(path);
    if w == 0 { return failure(GetLastError() as i32); }
    // FILE_READ_ATTRIBUTES, share all, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS.
    let h = CreateFileW(w, 128, 7, 0, 3, 2097152 | 33554432, 0);
    let e = GetLastError();
    let pending = h == 18446744073709551615 && delete_pending();
    heap_free(w);
    if h == 18446744073709551615 {
        if e == 2 || e == 3 || pending { return aukio::detail_FS_GONE; }
        return failure(e as i32);
    }
    let ok = file_id(h, id);
    let e2 = GetLastError();
    CloseHandle(h);
    if !ok { return failure(e2 as i32); }
    return 0;
}

fn same_id(a: u8[24]&, b: u8[24]&) -> bool {
    for k in 24 { if a[k] != b[k] { return false; } }
    return true;
}

// Opens or creates the lock file (a new one owner-only; a reparse point is opened as itself and refused), locks one
// byte far past its end with LockFileEx, so its content stays readable, and checks that the path, not following a
// reparse point, still names that file (volume and file id); if not, it closes it and tries again, eight times at
// most; a lock file that another process is deleting is waited for the same way. The handle, -1 when another handle
// holds the lock, NOT_SAME when the path kept changing or stayed in deletion, or the failure. The
// handle is not inheritable, and has DELETE access so that `fs_lock_remove` can delete the file through it. The file's
// owner is not checked: on Windows an elevated administrator's files belong to the Administrators group, so the check
// would refuse the caller's own lock files; keep lock files in a folder only the caller can write.
fn fs_lock(path: const u8[:]) -> i64 {
    var mine:  u8[24] = [0; 24];
    var there: u8[24] = [0; 24];
    for tries in 8 {
        var sd: u64 = 0;
        let sa = private_attrs(false, sd);
        if sa == 0 { return failure(GetLastError() as i32); }
        let w = long_path(path);
        if w == 0 {
            heap_free(sa);
            LocalFree(sd);
            return failure(GetLastError() as i32);
        }
        // GENERIC_READ | GENERIC_WRITE | DELETE, share all, OPEN_ALWAYS, FILE_FLAG_OPEN_REPARSE_POINT |
        // FILE_ATTRIBUTE_NORMAL.
        let h = CreateFileW(w, 3221225472 | 65536, 7, sa, 4, 2097152 | 128, 0);
        let e = GetLastError();
        let pending = h == 18446744073709551615 && e == 5 && delete_pending();
        heap_free(w);
        heap_free(sa);
        LocalFree(sd);
        if pending {
            // Another process is deleting the file at this name: its name goes once that handle closes.
            Sleep(1);
            continue;
        }
        if h == 18446744073709551615 { return failure(e as i32); }
        let a = handle_attrs(h);
        if a == 4294967295 || a & (FILE_ATTRIBUTE_REPARSE | FILE_ATTRIBUTE_DIRECTORY) != 0 {
            CloseHandle(h);
            return failure(87);
        }
        let ov = heap_alloc(32);
        put32(ov, 8, 4294967294);
        put32(ov, 12, 2147483647);
        // LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY, one byte.
        let locked = LockFileEx(h, 3, 0, 1, 0, ov) != 0;
        let le = GetLastError();
        heap_free(ov);
        if !locked {
            CloseHandle(h);
            if le == 33 || le == 997 { return -1; }
            return failure(le as i32);
        }
        if file_id(h, mine) && path_id(path, there) == 0 && same_id(mine, there) { return h as i64; }
        CloseHandle(h);
    }
    return aukio::detail_FS_NOT_SAME;
}

// Deletes the lock file locked as `h` through that handle (POSIX semantics where the file system has them) if `path`,
// not following a reparse point, still names it: 0, GONE when the path names nothing or something else (left in
// place), or the failure. `h` stays open: the caller releases it after.
fn fs_lock_remove(h: i64, path: const u8[:]) -> i64 {
    var mine:  u8[24] = [0; 24];
    var there: u8[24] = [0; 24];
    if !file_id(h as u64, mine) { return failure(GetLastError() as i32); }
    let r = path_id(path, there);
    if r != 0 { return r; }
    if !same_id(mine, there) { return aukio::detail_FS_GONE; }
    return delete_handle(h as u64);
}

// Closes a handle of the file-system calls.
fn fs_close(h: i64) { if h != -1 && h != 0 { CloseHandle(h as u64); } }

// Opens entry `name` (UTF-16 bytes) of folder `dir` relative to its handle: the handle, or the failure as a Windows
// error code.
fn nt_open(dir: i64, name: const u8[:], access: u32, options: u32) -> i64 {
    let text = heap_wide(name);
    let us = heap_alloc(16);
    put16(us, 0, name.len as u16);
    put16(us, 2, name.len as u16);
    put64(us, 8, text);
    let oa = heap_alloc(48);
    put32(oa, 0, 48);
    put64(oa, 8, dir as u64);
    put64(oa, 16, us);
    // OBJ_CASE_INSENSITIVE, as Win32 opens do.
    put32(oa, 24, 64);
    let iosb = heap_alloc(16);
    var h: u64 = 0;
    // FILE_OPEN, share read, write and delete. Another process's open that does not share what this one asks for
    // (STATUS_SHARING_VIOLATION) is usually brief (a removal, a creation), so it is retried, yielding the processor in
    // between (`Sleep(0)`: a `Sleep(1)` lasts a whole timer tick, about 15.6 ms, at the default resolution), until
    // SHARE_WAIT_NS after the first try, and only while the removal's budget (`share_budget_ns`, SHARE_BUDGET_NS per
    // `remove_tree` call) lasts. After that a sharing violation is reported at once, as a failure.
    var status = NtCreateFile(h, access, oa, iosb, 0, 0, 7, 1, options, 0, 0);
    if status == -1073741757 && share_budget_ns > 0 {
        let start = perf_ns();
        let until = start + min(SHARE_WAIT_NS, share_budget_ns);
        while status == -1073741757 && perf_ns() < until {
            Sleep(0);
            status = NtCreateFile(h, access, oa, iosb, 0, 0, 7, 1, options, 0, 0);
        }
        share_budget_ns = max(0, share_budget_ns - (perf_ns() - start));
    }
    heap_free(iosb);
    heap_free(oa);
    heap_free(us);
    heap_free(text);
    // An entry being deleted (STATUS_DELETE_PENDING) is as good as gone.
    if status == -1073741738 { return failure(2); }
    if status < 0 { return failure(RtlNtStatusToDosError(status) as i32); }
    return h as i64;
}

// How long one open waits out another process's unshared open, and how long all the opens of one `remove_tree` call
// may wait in total; what is left of that for the current call (reset by `fs_root`, which starts every call).
let SHARE_WAIT_NS:   i64 = 20000000;
let SHARE_BUDGET_NS: i64 = 50000000;
var share_budget_ns: i64 = 0;

// Monotonic nanoseconds from the performance counter, without the runtime's start (the file-system calls need none).
fn perf_ns() -> i64 {
    var f: i64 = 0;
    var c: i64 = 0;
    QueryPerformanceFrequency(f);
    QueryPerformanceCounter(c);
    if f <= 0 { return 0; }
    return (c / f) * 1000000000 + (c % f) * 1000000000 / f;
}

fn missing(r: i64) -> bool {
    let e = -1000 - r;
    return e == 2 || e == 3;
}

// Opens the folder that holds the last component of `path` (following reparse points, as any path) into `parent` and puts that
// component into `name`: 0 or the failure. A path that is only slashes, or whose last component is `.` or `..`, is
// EINVAL. Trailing slashes are ignored.
fn fs_root(path: const u8[:], parent: i64&, name: u8[>..]&) -> i64 {
    share_budget_ns = SHARE_BUDGET_NS;
    var dir:  u8[>..] = [];
    var base: u8[>..] = [];
    if !split(path, dir, base) { return failure(87); }
    var full: u8[>..] = [];
    if !long_dir(dir, full) { return failure(GetLastError() as i32); }
    let w = heap_wide(full);
    // FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES | SYNCHRONIZE, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS: the folder's
    // own path is followed, as any path.
    let h = CreateFileW(w, 1 | 128 | 1048576, 7, 0, 3, 33554432, 0);
    let e = GetLastError();
    heap_free(w);
    if h == 18446744073709551615 { return failure(e as i32); }
    parent = h as i64;
    name.clear();
    utf16_bytes(base, name);
    return 0;
}

// Opens entry `name` of folder `dir` as a folder, never following a reparse point: the new handle, NOT_FOLDER (a link, a
// file or anything else), GONE, OTHER_DEVICE (a folder on another device than `device`), or the failure.
fn fs_enter(dir: i64, name: const u8[:], device: u64) -> i64 {
    var h = nt_open(dir, name, ACCESS_ENTRY | ACCESS_LIST, OPEN_ENTRY);
    if h < 0 && -1000 - h == 5 {
        // No right to read it: still decide what it is, then refuse to list it if it is a folder.
        h = nt_open(dir, name, ACCESS_ENTRY, OPEN_ENTRY);
        if h >= 0 {
            let a = handle_attrs(h as u64);
            CloseHandle(h as u64);
            if a != 4294967295 && a & FILE_ATTRIBUTE_DIRECTORY != 0 && a & FILE_ATTRIBUTE_REPARSE == 0 { return failure(5); }
            return aukio::detail_FS_NOT_FOLDER;
        }
    }
    if h < 0 {
        if missing(h) { return aukio::detail_FS_GONE; }
        return h;
    }
    let a = handle_attrs(h as u64);
    if a == 4294967295 || a & FILE_ATTRIBUTE_REPARSE != 0 || a & FILE_ATTRIBUTE_DIRECTORY == 0 {
        CloseHandle(h as u64);
        return aukio::detail_FS_NOT_FOLDER;
    }
    return h;
}

// Every folder is on "the same device": a mount point is a reparse point, which is never entered.
fn fs_device(h: i64) -> u64 { return 0; }

// Marks the file or folder open as `h` for deletion: POSIX semantics (the name goes at once), read-only files
// included, or the classic disposition where the file system lacks those. 0 or the failure.
fn delete_handle(h: u64) -> i64 {
    let b = heap_alloc(8);
    // FILE_DISPOSITION_FLAG_DELETE | POSIX_SEMANTICS | IGNORE_READONLY_ATTRIBUTE.
    put32(b, 0, 1 | 2 | 16);
    var r: i64 = 0;
    if SetFileInformationByHandle(h, 21, b, 4) == 0 {
        let e = GetLastError();
        if e == 87 || e == 50 || e == 1 {
            put32(b, 0, 1);
            if SetFileInformationByHandle(h, 4, b, 1) == 0 { r = failure(GetLastError() as i32); }
        } else {
            r = failure(e as i32);
        }
    }
    heap_free(b);
    return r;
}

// Removes entry `name` of folder `dir`, which is not a folder (a reparse point is removed itself): 0, GONE, IS_FOLDER (a folder
// is there now), or the failure.
fn fs_unlink(dir: i64, name: const u8[:]) -> i64 {
    let h = nt_open(dir, name, ACCESS_ENTRY, OPEN_ENTRY);
    if h < 0 {
        if missing(h) { return aukio::detail_FS_GONE; }
        return h;
    }
    let a = handle_attrs(h as u64);
    if a != 4294967295 && a & FILE_ATTRIBUTE_DIRECTORY != 0 && a & FILE_ATTRIBUTE_REPARSE == 0 {
        CloseHandle(h as u64);
        return aukio::detail_FS_IS_FOLDER;
    }
    let r = delete_handle(h as u64);
    CloseHandle(h as u64);
    return r;
}

// Deletes the folder open as `h` through its own handle and closes it: 0, GONE (it was deleted meanwhile and nothing has
// its name), NOT_FOLDER (it was deleted meanwhile and another entry has its name now), NOT_SAME (it is not empty:
// entries were added after it was listed), or the failure. Checking that `name` still names it first means a
// replacement is reported rather than left behind unseen.
fn fs_rmdir(parent: i64, name: const u8[:], h: i64) -> i64 {
    var mine:  u8[24] = [0; 24];
    var there: u8[24] = [0; 24];
    if !file_id(h as u64, mine) {
        let gone = handle_gone();
        let e = GetLastError();
        CloseHandle(h as u64);
        if !gone { return failure(e as i32); }
        return name_now(parent, name);
    }
    let o = nt_open(parent, name, ACCESS_ENTRY, OPEN_ENTRY);
    if o < 0 {
        CloseHandle(h as u64);
        if missing(o) { return aukio::detail_FS_GONE; }
        return o;
    }
    let read = file_id(o as u64, there);
    CloseHandle(o as u64);
    if read && !same_id(mine, there) {
        CloseHandle(h as u64);
        return aukio::detail_FS_NOT_FOLDER;
    }
    let r = delete_handle(h as u64);
    if r < 0 && handle_gone() {
        CloseHandle(h as u64);
        return name_now(parent, name);
    }
    CloseHandle(h as u64);
    // ERROR_DIR_NOT_EMPTY.
    if r == failure(145) { return aukio::detail_FS_NOT_SAME; }
    return r;
}

// After the folder walked as `name` of `parent` turned out to be deleted: GONE when nothing has its name, NOT_FOLDER
// when another entry does now.
fn name_now(parent: i64, name: const u8[:]) -> i64 {
    let o = nt_open(parent, name, ACCESS_ENTRY, OPEN_ENTRY);
    if o >= 0 {
        CloseHandle(o as u64);
        return aukio::detail_FS_NOT_FOLDER;
    }
    return aukio::detail_FS_GONE;
}

// Appends the names (UTF-16 bytes, not `.` and `..`) of one bounded read of folder `dir`'s listing with their bounds: 1
// when it read something, 0 at the end, GONE when the folder was deleted after it was opened, or the failure. One
// GetFileInformationByHandleEx of at most LISTING bytes:
// FileFullDirectoryInfo continues where the handle's last read stopped, FileFullDirectoryRestartInfo starts again,
// which is also what a handle's first read does.
fn fs_list(dir: i64, restart: bool, names: u8[>..]&, bounds: i64[>..]&) -> i64 {
    if listing == 0 { listing = heap_alloc(LISTING); }
    let class: u32 = if restart { 15 } else { 14 };
    var rec: u8[600] = [0; 600];
    if GetFileInformationByHandleEx(dir as u64, class, listing, LISTING as u32) == 0 {
        let gone = handle_gone();
        let e = GetLastError();
        if e == 18 { return 0; }
        if gone { return aukio::detail_FS_GONE; }
        return failure(e as i32);
    }
    var off: u64 = 0;
    loop {
        // FILE_FULL_DIR_INFO: NextEntryOffset at 0, FileNameLength at 60, FileName at 68.
        let next = get32(listing, off as i64);
        let n = get32(listing, off as i64 + 60) as i64;
        if n > 0 && n <= 600 && (off as i64) + 68 + n <= LISTING {
            peek(rec[0], listing + off + 68, n as u64);
            let nm = rec[..n];
            let dot = (n == 2 && nm[0] == '.' && nm[1] == 0) || (n == 4 && nm[0] == '.' && nm[1] == 0 && nm[2] == '.' && nm[3] == 0);
            if !dot {
                bounds.push(names.len);
                names.append(nm);
                bounds.push(names.len);
            }
        }
        if next == 0 { break; }
        off += next;
        if off as i64 >= LISTING { return failure(13); }
    }
    return 1;
}

// A name (UTF-16 bytes) as UTF-8 text, appended to `out`.
fn fs_name_text(name: const u8[:], out: u8[>..]&) {
    if name.len < 2 { return; }
    let p = heap_wide(name);
    let units = (name.len / 2) as i32;
    let size = WideCharToMultiByte_size(65001, 0, p, units, 0, 0, 0, 0);
    let start = out.len;
    for k in size { out.push(0); }
    if size > 0 { WideCharToMultiByte(65001, 0, p, units, out[start], size, 0, 0); }
    heap_free(p);
}
