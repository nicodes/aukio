namespace aukio;
import src.types.types;

// File-system primitives that are safe against links (3.18): the kind of a path without following it, a private
// folder, the removal of a tree that never follows a link, and a file lock the system releases when its holder dies.
// They are plain blocking calls: they work with or without a task table, and under the simulation backend they touch
// the real file system. The walk of `remove_tree` is here, once for every system, on top of a few backend calls that
// work relative to open folders (`aukio_sys::fs_*`); names stay in the backend's own encoding (bytes on Linux and
// macOS, UTF-16 on Windows) until a failure is reported.

// What is at a path, found without following a link there.
enum PathKind {
    // Nothing: no entry by that name, or a parent component is not a folder.
    Missing,
    // A regular file.
    File,
    // A folder (directory).
    Folder,
    // A symbolic link, whatever it points to (or nothing). On Windows any reparse point: a symbolic link, a junction, a
    // mount point, a cloud placeholder.
    Link,
    // Anything else: a device, a named pipe, a socket.
    Other,
}

// The result of `aukio::path_kind`: `err` is `Err.Ok` unless the kind could not be read (for example
// `Err.PermissionDenied` when a parent folder may not be searched); `kind` is meaningful only then.
struct PathInfo { err: Err, kind: PathKind }

// The result of `aukio::create_private_dir`: `Err.Ok` when the folder was created; `existed` is true when anything was
// already at the path (a file, a folder, a link, even a dangling one), with `err` the system's code for it.
struct Created { err: Err, existed: bool }

// Bounds for `aukio::remove_tree`. `max_entries` counts every entry the call looks at, the root included, whether it
// removes it, fails to, or finds it gone. `max_depth` is how many folders deep below the root it goes; at most 1024.
struct TreeLimits { max_entries: i64 = 100000, max_depth: i64 = 64 }

// How `aukio::remove_tree` ended.
enum TreeEnd {
    // Everything at the path was removed.
    Done,
    // Nothing was at the path.
    Missing,
    // `max_entries` stopped it; call it again to continue.
    EntryLimit,
    // Folders deeper than `max_depth` were left, with the folders above them.
    DepthLimit,
    // The walk finished, but some entries could not be removed (`failed` of them).
    Failed,
}

// The result of `aukio::remove_tree`: how it ended, how many entries it removed and how many it could not, and the
// first failure: its error, and its path relative to the root in the first `failure_n` bytes of the `failure` slice
// the caller passed (cut to fit). `err` is `Err.Ok` when nothing failed. A path that is not usable (empty, ending in
// `.` or `..`, holding a NUL byte) or limits out of range are `Failed` with `Err.Invalid`.
struct Removed { end: TreeEnd, removed: i64, failed: i64, err: Err, failure_n: i64 }

// A lock taken with `aukio::try_lock_file`: an open descriptor (handle on Windows) the lock lives on. -1 when none.
struct FileLock { handle: i64 = -1 }

// The result of `aukio::try_lock_file`: `Err.Ok` and the lock, `Err.Again` when another holder has it, or the failure.
struct Locked { err: Err, lock: FileLock }

// What the backend's `fs_enter` reports besides a folder handle (zero or more) or a failure (-(1000 + code)).
let detail_FS_NOT_FOLDER:   i64 = -2;
let detail_FS_GONE:         i64 = -3;
let detail_FS_OTHER_DEVICE: i64 = -4;
let detail_FS_IS_FOLDER:    i64 = -5;
// "Any device": what the root is entered with.
let detail_FS_ANY_DEVICE: u64 = 18446744073709551615;

// Whether `path` can name a file at all: not empty and without a NUL byte.
fn detail_fs_path_ok(path: const u8[:]) -> bool {
    if path.len == 0 { return false; }
    for b in path { if b == 0 { return false; } }
    return true;
}

// The kind of entry at `path`, without following a link there (links in its parent folders are followed). Advisory:
// another process may change the path right after. Never use it to decide whether to follow a path.
fn aukio::path_kind(path: const u8[:]) -> aukio::PathInfo {
    if !detail_fs_path_ok(path) { return aukio::PathInfo { aukio::Err.Invalid, aukio::PathKind.Missing }; }
    let k = aukio_sys::fs_kind(path);
    if k < 0 { return aukio::PathInfo { aukio_sys::err_of((-1000 - k) as i32), aukio::PathKind.Missing }; }
    if k == 1 { return aukio::PathInfo { aukio::Err.Ok, aukio::PathKind.File }; }
    if k == 2 { return aukio::PathInfo { aukio::Err.Ok, aukio::PathKind.Folder }; }
    if k == 3 { return aukio::PathInfo { aukio::Err.Ok, aukio::PathKind.Link }; }
    if k == 4 { return aukio::PathInfo { aukio::Err.Ok, aukio::PathKind.Other }; }
    return aukio::PathInfo { aukio::Err.Ok, aukio::PathKind.Missing };
}

// Creates exactly one folder at `path`, readable, writable and searchable by the calling user only, or fails. It fails
// with `existed` when anything is at the path, a dangling link included, and never changes what was there. On Linux
// and macOS the folder's mode is 0700 whatever the umask, and is never wider at any moment; the call also fails if,
// right after creating it, what is at the path is not a folder owned by the caller (someone swapped it). On Windows
// the folder gets a protected access list that grants full control to the current user's account only, inherited
// by everything created inside it; administrators can still take it by privilege, and a file system without access
// lists (FAT, exFAT) protects nothing. Parent folders must exist; links in them are followed.
fn aukio::create_private_dir(path: const u8[:]) -> aukio::Created {
    if !detail_fs_path_ok(path) { return aukio::Created { aukio::Err.Invalid, false }; }
    let r = aukio_sys::fs_private_dir(path);
    if r == 0 { return aukio::Created { aukio::Err.Ok, false }; }
    if r > 0 { return aukio::Created { aukio_sys::err_of(r as i32), true }; }
    return aukio::Created { aukio_sys::err_of((-1000 - r) as i32), false };
}

// Opens or creates the lock file at `path` and takes an exclusive lock on it without waiting: `Err.Again` when another
// open of it holds the lock (in this process too). A link at the path is never followed (`Err.Os`), and a path that
// is not a regular file is refused (`Err.Invalid`); the file's content is never read, written or truncated. A new
// file is the caller's only (mode 0600 on Linux and macOS, the owner-only access list on Windows). The lock lasts
// until `aukio::unlock_file` or until the process ends, however it ends: the system drops it with the process's
// descriptors. A child started with `aukio::spawn_process` never holds it (the descriptor is close-on-exec, the
// Windows handle is not inheritable). Use it on local file systems: on network file systems it is only as reliable as
// the server's lock manager.
fn aukio::try_lock_file(path: const u8[:]) -> aukio::Locked {
    if !detail_fs_path_ok(path) { return aukio::Locked { aukio::Err.Invalid, aukio::FileLock {} }; }
    let r = aukio_sys::fs_lock(path);
    if r >= 0 { return aukio::Locked { aukio::Err.Ok, aukio::FileLock { r } }; }
    if r == -1 { return aukio::Locked { aukio::Err.Again, aukio::FileLock {} }; }
    return aukio::Locked { aukio_sys::err_of((-1000 - r) as i32), aukio::FileLock {} };
}

// Releases a lock from `aukio::try_lock_file` (closes its descriptor). A lock that is not held is ignored.
fn aukio::unlock_file(lock: aukio::FileLock) {
    if lock.handle >= 0 { aukio_sys::fs_close(lock.handle); }
}

// One open folder of the walk: its handle, its own name (bytes `name_off..name_off + name_len` of the walk's path
// store), the range of its listed names (`first..last` in the walk's bounds) and the next one to look at, whether it
// was listed a second time, and whether something in it stays (so it cannot be removed).
struct detail_FsLevel {
    dir:      i64  = -1,
    name_off: i64  = 0,
    name_len: i64  = 0,
    first:    i64  = 0,
    last:     i64  = 0,
    next:     i64  = 0,
    relisted: bool = false,
    keeps:    bool = false,
}

// The walk's state, kept in globals so the walk is one flat loop: the open folders, every listed name (bytes) with
// their bounds as start and end pairs, and the names of the open folders for reporting a path.
var detail_fs_levels: detail_FsLevel[>..] = [];
var detail_fs_names:  u8[>..]             = [];
var detail_fs_bounds: i64[>..]            = [];
var detail_fs_path:   u8[>..]             = [];
var detail_fs_cur:    u8[>..]             = [];

// Copies name `k` of the listing into `detail_fs_cur`.
fn detail_fs_take(k: i64) {
    detail_fs_cur.clear();
    let s = detail_fs_bounds[2 * k];
    let e = detail_fs_bounds[2 * k + 1];
    for i in e - s { detail_fs_cur.push(detail_fs_names[s + i]); }
}

// Records a failure: counts it, and keeps the first one's error and path (relative to the root, `/` between names).
fn detail_fs_fail(r: aukio::Removed&, e: aukio::Err, name: const u8[:], failure: u8[:]) {
    r.failed += 1;
    if r.failed > 1 { return; }
    r.err = e;
    var text: u8[>..] = [];
    for k in detail_fs_levels.len {
        if k > 0 {
            let l = detail_fs_levels[k];
            aukio_sys::fs_name_text(detail_fs_path[l.name_off..l.name_off + l.name_len], text);
            text.push('/');
        }
    }
    aukio_sys::fs_name_text(name, text);
    let n = min(text.len, failure.len);
    for i in n { failure[i] = text[i]; }
    r.failure_n = n;
}

// Lists folder `dir` into the walk's names; false (and the failure) when it cannot be listed.
fn detail_fs_list(level: i64) -> i64 {
    let first = detail_fs_bounds.len / 2;
    let r = aukio_sys::fs_list(detail_fs_levels[level].dir, detail_fs_names, detail_fs_bounds);
    detail_fs_levels[level].first = first;
    detail_fs_levels[level].next = first;
    detail_fs_levels[level].last = detail_fs_bounds.len / 2;
    return r;
}

// Opens a new level for folder handle `h` named by `detail_fs_cur`, lists it, and reports a listing failure.
fn detail_fs_push(h: i64, r: aukio::Removed&, failure: u8[:]) {
    let off = detail_fs_path.len;
    for b in detail_fs_cur { detail_fs_path.push(b); }
    detail_fs_levels.push(detail_FsLevel { h, off, detail_fs_cur.len, 0, 0, 0, false, false });
    let top = detail_fs_levels.len - 1;
    let l = detail_fs_list(top);
    if l < 0 {
        // A folder that cannot be listed stays, and so does everything above it.
        detail_fs_fail(r, aukio_sys::err_of((-1000 - l) as i32), detail_fs_cur, failure);
        detail_fs_levels[top].keeps = true;
    }
}

// Closes every open folder and the root's parent, and empties the walk's state.
fn detail_fs_reset(parent: i64) {
    for k in detail_fs_levels.len { aukio_sys::fs_close(detail_fs_levels[k].dir); }
    if parent >= 0 { aukio_sys::fs_close(parent); }
    detail_fs_levels.clear();
    detail_fs_names.clear();
    detail_fs_bounds.clear();
    detail_fs_path.clear();
    detail_fs_cur.clear();
}

// Removes the file, link or folder at `path`, with everything in a folder, and never follows a link to do it: below
// the root no path is resolved again, every entry is opened relative to its open folder, a link (on Windows any
// reparse point) at any depth, the root included, is removed itself, and a folder is entered only by an open that
// refuses a link at that instant. It does not enter a folder on another device (a mount point); that counts as a
// failure. Links in the parent folders of `path` are followed, as with any path: pass a path whose parents only
// trusted users can change.
//
// It removes what the calling user may remove and goes on past what it may not (counted in `failed`, the first
// reported with its relative path in `failure`); the folders above such an entry stay. `limits` bound the work: it
// stops after `max_entries` entries with `TreeEnd.EntryLimit` (call it again to continue: what is gone costs nothing
// the next time), and leaves folders deeper than `max_depth` with `TreeEnd.DepthLimit`. It holds one descriptor per
// level, so a deep tree needs as many free descriptors as levels. It blocks while it works; in a game loop pass a
// `max_entries` of a few hundred per frame and call it until it returns `Done` or `Missing`.
fn aukio::remove_tree(path: const u8[:], limits: aukio::TreeLimits, failure: u8[:]) -> aukio::Removed {
    var r = aukio::Removed { aukio::TreeEnd.Done, 0, 0, aukio::Err.Ok, 0 };
    if !detail_fs_path_ok(path) || limits.max_entries < 1 || limits.max_depth < 0 || limits.max_depth > 1024 {
        r.end = aukio::TreeEnd.Failed;
        r.err = aukio::Err.Invalid;
        return r;
    }
    detail_fs_reset(-1);
    var parent: i64 = -1;
    let root = aukio_sys::fs_root(path, parent, detail_fs_cur);
    if root < 0 {
        r.end = aukio::TreeEnd.Failed;
        r.err = aukio_sys::err_of((-1000 - root) as i32);
        detail_fs_reset(parent);
        return r;
    }
    var seen:   i64  = 0;
    var deep:   bool = false;
    var capped: bool = false;
    var device: u64  = detail_FS_ANY_DEVICE;
    // The root itself: a folder to walk, or an entry to remove. An entry that turns into a folder while it is being
    // removed is looked at again, a few times at most.
    var tries = 0;
    loop {
        seen += 1;
        tries += 1;
        let h = aukio_sys::fs_enter(parent, detail_fs_cur, detail_FS_ANY_DEVICE);
        if h >= 0 {
            device = aukio_sys::fs_device(h);
            detail_fs_push(h, r, failure);
            break;
        }
        if h == detail_FS_GONE {
            r.end = aukio::TreeEnd.Missing;
            detail_fs_reset(parent);
            return r;
        }
        if h == detail_FS_NOT_FOLDER {
            let u = aukio_sys::fs_unlink(parent, detail_fs_cur);
            if u == 0 {
                r.removed = 1;
            } else if u == detail_FS_GONE {
                r.end = aukio::TreeEnd.Missing;
            } else if u == detail_FS_IS_FOLDER && tries < 4 {
                continue;
            } else {
                r.end = aukio::TreeEnd.Failed;
                detail_fs_fail(r, aukio_sys::err_of((-1000 - u) as i32), detail_fs_cur, failure);
            }
            detail_fs_reset(parent);
            return r;
        }
        r.end = aukio::TreeEnd.Failed;
        detail_fs_fail(r, aukio_sys::err_of((-1000 - h) as i32), detail_fs_cur, failure);
        detail_fs_reset(parent);
        return r;
    }
    while detail_fs_levels.len > 0 {
        let top = detail_fs_levels.len - 1;
        let lv = detail_fs_levels[top];
        if lv.next >= lv.last {
            if !lv.keeps && !lv.relisted {
                // It seems empty now: list it once more, for entries added meanwhile.
                detail_fs_names.resize(if lv.first > 0 { detail_fs_bounds[2 * lv.first - 1] } else { 0 });
                detail_fs_bounds.resize(2 * lv.first);
                detail_fs_levels[top].relisted = true;
                let l = detail_fs_list(top);
                if l < 0 {
                    detail_fs_cur.clear();
                    detail_fs_fail(r, aukio_sys::err_of((-1000 - l) as i32), detail_fs_cur, failure);
                    detail_fs_levels[top].keeps = true;
                }
                continue;
            }
            // Done with this folder: remove it unless something in it stays, then go back to its parent.
            detail_fs_cur.clear();
            for i in lv.name_len { detail_fs_cur.push(detail_fs_path[lv.name_off + i]); }
            let up = if top > 0 { detail_fs_levels[top - 1].dir } else { parent };
            // The folder's handle is closed by either call; the level is gone before a failure is reported, so the
            // reported path ends with the folder's own name.
            detail_fs_levels.resize(top);
            var stays = lv.keeps;
            if lv.keeps {
                aukio_sys::fs_close(lv.dir);
            } else {
                let d = aukio_sys::fs_rmdir(up, detail_fs_cur, lv.dir);
                if d == 0 {
                    r.removed += 1;
                } else if d != detail_FS_GONE {
                    detail_fs_fail(r, aukio_sys::err_of((-1000 - d) as i32), detail_fs_cur, failure);
                    stays = true;
                }
            }
            detail_fs_path.resize(lv.name_off);
            detail_fs_names.resize(if lv.first > 0 { detail_fs_bounds[2 * lv.first - 1] } else { 0 });
            detail_fs_bounds.resize(2 * lv.first);
            if top > 0 && stays { detail_fs_levels[top - 1].keeps = true; }
            continue;
        }
        if seen >= limits.max_entries {
            capped = true;
            break;
        }
        seen += 1;
        detail_fs_levels[top].next = lv.next + 1;
        detail_fs_take(lv.next);
        let h = aukio_sys::fs_enter(lv.dir, detail_fs_cur, device);
        if h >= 0 {
            if top + 1 > limits.max_depth {
                aukio_sys::fs_close(h);
                deep = true;
                detail_fs_levels[top].keeps = true;
            } else {
                detail_fs_push(h, r, failure);
            }
            continue;
        }
        if h == detail_FS_GONE { continue; }
        if h == detail_FS_NOT_FOLDER {
            let u = aukio_sys::fs_unlink(lv.dir, detail_fs_cur);
            if u == 0 {
                r.removed += 1;
            } else if u == detail_FS_IS_FOLDER {
                // It became a folder after it was opened: look at it again (it counts as another entry).
                detail_fs_levels[top].next = lv.next;
            } else if u != detail_FS_GONE {
                detail_fs_fail(r, aukio_sys::err_of((-1000 - u) as i32), detail_fs_cur, failure);
                detail_fs_levels[top].keeps = true;
            }
            continue;
        }
        if h == detail_FS_OTHER_DEVICE {
            detail_fs_fail(r, aukio::Err.Unsupported, detail_fs_cur, failure);
        } else {
            detail_fs_fail(r, aukio_sys::err_of((-1000 - h) as i32), detail_fs_cur, failure);
        }
        detail_fs_levels[top].keeps = true;
    }
    detail_fs_reset(parent);
    if capped {
        r.end = aukio::TreeEnd.EntryLimit;
    } else if deep {
        r.end = aukio::TreeEnd.DepthLimit;
    } else if r.failed > 0 {
        r.end = aukio::TreeEnd.Failed;
    }
    return r;
}
