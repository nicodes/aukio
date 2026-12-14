namespace aukio;
import src.types.types;

// File-system primitives that are safe against links (3.18): the kind of a path without following it, who may change
// it, the target of a link without following it, a private folder, a bounded listing of a folder, the removal of a
// tree that never follows a link, and a file lock the system releases when its holder dies.
// They are plain blocking calls: they work with or without a task table, and under the simulation backend they touch
// the real file system. The walk of `remove_tree` is here, once for every system, on top of a few backend calls that
// work relative to open folders (`aukio_sys::fs_*`); names stay in the backend's own encoding (bytes on Linux and
// macOS, UTF-16 on Windows) until a failure is reported.
//
// Every call that takes a path reads it the same way. Trailing separators are dropped (`/`, and on Windows `\` too),
// so `dir/` and `dir//` name `dir` itself, and a link there is the link, never what it points to. A path whose last
// component is `.` or `..` is refused with `Err.Invalid`: it names a folder only by going through the one before it.
// A root (`/`, `C:\`) keeps its separator. Links in the parent folders are followed, as with any path.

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
// the caller passed (cut to fit). `err` is `Err.Ok` when nothing failed. `stopped` is true when the call ended before
// it had seen the whole tree as it is now: it reached `max_entries`, or another process changed the tree under it in
// a way it could not follow to the end. With `EntryLimit` it always is; with `DepthLimit` or `Failed` it means removable
// entries may remain, so call again (with a larger limit if the limit was filled), where `stopped` false means
// everything left was seen and could not be removed. A path that is
// not usable (empty, ending in `.` or `..`, holding a NUL byte) or limits out of range are `Failed` with `Err.Invalid`.
struct Removed { end: TreeEnd, removed: i64, failed: i64, err: Err, failure_n: i64, stopped: bool = false }

// A lock taken with `aukio::try_lock_file`: the open descriptor (handle on Windows) the lock lives on, and the number
// of that taking, so that a copy of a lock already released is recognised even when the system has given the same
// descriptor number to something else. `FileLock {}` is no lock.
struct FileLock { handle: i64 = -1, id: i64 = 0 }

// The result of `aukio::try_lock_file`: `Err.Ok` and the lock, `Err.Again` when another holder has it, or the failure.
struct Locked { err: Err, lock: FileLock }

// What the backend's `fs_enter` reports besides a folder handle (zero or more) or a failure (-(1000 + code)).
let detail_FS_NOT_FOLDER:   i64 = -2;
let detail_FS_GONE:         i64 = -3;
let detail_FS_OTHER_DEVICE: i64 = -4;
let detail_FS_IS_FOLDER:    i64 = -5;
// `fs_lock` found the path naming another file than the one it locked, every time it tried.
let detail_FS_NOT_SAME: i64 = -6;
// `fs_read_link` found no link at the path, or a link whose target it cannot report whole.
let detail_FS_NOT_LINK:   i64 = -7;
let detail_FS_LINK_UNSUP: i64 = -8;

// The longest link target `aukio::read_link` reports, in bytes (UTF-8 on Windows).
let LINK_MAX: i64 = 4096;

// The live locks: pairs of descriptor and taking number. A lock is released only through an entry here, so releasing a
// copy twice, or a copy of a lock that is gone, never closes a descriptor that now belongs to something else. The
// calls are for one thread at a time, like the rest of the runtime.
var detail_fs_locks:   i64[>..] = [];
var detail_fs_lock_id: i64      = 0;

// The index of `lock` among the live locks (its first number), or -1.
fn detail_fs_lock_at(lock: aukio::FileLock) -> i64 {
    if lock.handle < 0 || lock.id <= 0 { return -1; }
    var k = 0;
    while k < detail_fs_locks.len {
        if detail_fs_locks[k] == lock.handle && detail_fs_locks[k + 1] == lock.id { return k; }
        k += 2;
    }
    return -1;
}

// Forgets live lock entry `k` and closes its descriptor.
fn detail_fs_lock_drop(k: i64) {
    aukio_sys::fs_close(detail_fs_locks[k]);
    let last = detail_fs_locks.len - 2;
    detail_fs_locks[k] = detail_fs_locks[last];
    detail_fs_locks[k + 1] = detail_fs_locks[last + 1];
    detail_fs_locks.resize(last);
}

// The error of a backend failure code (-(1000 + the system's code)).
fn detail_fs_err(code: i64) -> aukio::Err { return aukio_sys::err_of((-1000 - code) as i32); }

// The machine a Linux kernel reports (`uname`'s machine field) as the backend's code: 1 for x86_64, 2 for aarch64,
// 0 for anything else. The file-system calls know the flag values, system-call numbers and `stat` layout of exactly
// these two; on any other machine they return `Err.Unsupported` instead of guessing.
fn aukio::detail_linux_arch(machine: const u8[:]) -> i64 {
    if machine == "x86_64" { return 1; }
    if machine == "aarch64" { return 2; }
    return 0;
}

// Whether `path` can name a file at all: not empty and without a NUL byte.
fn detail_fs_path_ok(path: const u8[:]) -> bool {
    if path.len == 0 { return false; }
    for b in path { if b == 0 { return false; } }
    return true;
}

// The path forms every call of this file takes, one rule for all of them: trailing separators are dropped (`/`, and on
// Windows `\` too) before the path is used, so `dir/` and `dir//` name `dir` itself and a link there is not followed;
// a path whose last component is `.` or `..` is refused (`Err.Invalid`), since it can only be reached by following what
// is before it. A root (`/`, `C:\`) keeps its separator. Without this, the system resolves `link/` and `link/.`
// through the link. `out` gets the path to use; false when it is refused.
fn aukio::detail_fs_form(path: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if !detail_fs_path_ok(path) { return false; }
    var end = path.len;
    while end > 0 && aukio_sys::fs_sep(path[end - 1]) { end -= 1; }
    if end == 0 {
        out.append(path[..1]);
        return true;
    }
    // A drive (`C:`, `\\?\C:`) with a separator after it is the drive's root, not its current folder.
    if end < path.len && path[end - 1] == ':' && aukio_sys::fs_sep('\\') { end += 1; }
    var cut = end;
    while cut > 0 && !aukio_sys::fs_sep(path[cut - 1]) { cut -= 1; }
    let last = path[cut..end];
    if last == "." || last == ".." { return false; }
    out.append(path[..end]);
    return true;
}

// The kind of entry at `path`, without following a link there (links in its parent folders are followed). Advisory:
// another process may change the path right after. Never use it to decide whether to follow a path.
fn aukio::path_kind(path: const u8[:]) -> aukio::PathInfo {
    var p: u8[>..] = [];
    if !aukio::detail_fs_form(path, p) { return aukio::PathInfo { aukio::Err.Invalid, aukio::PathKind.Missing }; }
    if !aukio_sys::fs_ready() { return aukio::PathInfo { aukio::Err.Unsupported, aukio::PathKind.Missing }; }
    let k = aukio_sys::fs_kind(p[..]);
    if k < 0 { return aukio::PathInfo { aukio_sys::err_of((-1000 - k) as i32), aukio::PathKind.Missing }; }
    if k == 1 { return aukio::PathInfo { aukio::Err.Ok, aukio::PathKind.File }; }
    if k == 2 { return aukio::PathInfo { aukio::Err.Ok, aukio::PathKind.Folder }; }
    if k == 3 { return aukio::PathInfo { aukio::Err.Ok, aukio::PathKind.Link }; }
    if k == 4 { return aukio::PathInfo { aukio::Err.Ok, aukio::PathKind.Other }; }
    return aukio::PathInfo { aukio::Err.Ok, aukio::PathKind.Missing };
}

// Creates exactly one folder at `path`, readable, writable and searchable by the calling user only, or fails. It fails
// with `existed` when anything is at the path, a dangling link included, and never changes what was there. On Linux
// and macOS the folder's mode is exactly 0700 when the call returns, whatever the umask, and never wider at any moment
// (the umask is never changed); the call also fails if, right after creating it, what is at the path is not a folder
// owned by the caller (someone swapped it). On Windows
// the folder gets a protected access list that grants full control to the current user's account only, inherited
// by everything created inside it; administrators can still take it by privilege, and a file system without access
// lists (FAT, exFAT) protects nothing. Parent folders must exist; links in them are followed.
fn aukio::create_private_dir(path: const u8[:]) -> aukio::Created {
    var p: u8[>..] = [];
    if !aukio::detail_fs_form(path, p) { return aukio::Created { aukio::Err.Invalid, false }; }
    if !aukio_sys::fs_ready() { return aukio::Created { aukio::Err.Unsupported, false }; }
    let r = aukio_sys::fs_private_dir(p[..]);
    if r == 0 { return aukio::Created { aukio::Err.Ok, false }; }
    if r > 0 { return aukio::Created { aukio_sys::err_of(r as i32), true }; }
    return aukio::Created { aukio_sys::err_of((-1000 - r) as i32), false };
}

// The check `aukio::create_private_dir` makes right after creating its folder, on whatever is at `path` now: for tests,
// which use it on a folder put there beforehand to stand in for one swapped in after the `mkdir`.
fn aukio::detail_private_check(path: const u8[:]) -> aukio::Err {
    if !detail_fs_path_ok(path) { return aukio::Err.Invalid; }
    if !aukio_sys::fs_ready() { return aukio::Err.Unsupported; }
    let r = aukio_sys::fs_private_check(path);
    return if r == 0 { aukio::Err.Ok } else { detail_fs_err(r) };
}

// Opens or creates the lock file at `path` and takes an exclusive lock on it without waiting: `Err.Again` when another
// open of it holds the lock (in this process too). A link at the path is never followed (`Err.Os`), a path that is not
// a regular file is refused (`Err.Invalid`), and on Linux and macOS so is a file another user owns
// (`Err.PermissionDenied`); the file's content is never read, written or truncated. A new file is the caller's only
// (mode 0600 on Linux and macOS, the owner-only access list on Windows).
//
// Once locked, the call checks that the path still names the very file it locked (device and inode; volume and file
// id on Windows), without following a link: a lock file that another process deleted, or replaced, between this
// call's open and its lock is not a lock on the path. Then it opens the path again and retries, a few times, and
// reports `Err.Again` if the path keeps changing. So a lock that is returned was, at that instant, the lock of the file
// the path names; while it is held, a process that also uses these calls can only remove that file through
// `aukio::remove_locked_file`, which needs this lock.
//
// The lock lasts until `aukio::unlock_file` or `aukio::remove_locked_file`, or until the process ends, however it ends:
// the system drops it with the process's descriptors. A child started with `aukio::spawn_process` never holds it (the
// descriptor is close-on-exec, the Windows handle is not inheritable). Use it on local file systems: on network file
// systems it is only as reliable as the server's lock manager.
fn aukio::try_lock_file(path: const u8[:]) -> aukio::Locked {
    var p: u8[>..] = [];
    if !aukio::detail_fs_form(path, p) { return aukio::Locked { aukio::Err.Invalid, aukio::FileLock {} }; }
    if !aukio_sys::fs_ready() { return aukio::Locked { aukio::Err.Unsupported, aukio::FileLock {} }; }
    let r = aukio_sys::fs_lock(p[..]);
    if r == -1 || r == detail_FS_NOT_SAME { return aukio::Locked { aukio::Err.Again, aukio::FileLock {} }; }
    if r < 0 { return aukio::Locked { detail_fs_err(r), aukio::FileLock {} }; }
    detail_fs_lock_id += 1;
    detail_fs_locks.push(r);
    detail_fs_locks.push(detail_fs_lock_id);
    return aukio::Locked { aukio::Err.Ok, aukio::FileLock { r, detail_fs_lock_id } };
}

// Releases a lock from `aukio::try_lock_file` and sets `lock` to no lock. A lock that is not held (already released,
// a copy of a released lock, or `FileLock {}`) is ignored: nothing is closed.
fn aukio::unlock_file(lock: aukio::FileLock&) {
    let k = detail_fs_lock_at(lock);
    if k >= 0 { detail_fs_lock_drop(k); }
    lock = aukio::FileLock {};
}

// Removes the lock file at `path` while holding its lock, then releases the lock and sets `lock` to no lock: what a
// process that found a lock file whose owner is gone does last. The path is removed only if it still names the file
// `lock` holds (checked without following a link; on Windows the file is deleted through the locked handle itself), so
// a sweeper never removes a lock file that another process created after the one it locked was gone. `Err.Ok` when it
// was removed; `Err.NotFound` when the path no longer names the locked file (nothing there, or another entry, which is
// left in place); `Err.Invalid` when `lock` is not held; otherwise the failure. The lock is released in every case.
fn aukio::remove_locked_file(lock: aukio::FileLock&, path: const u8[:]) -> aukio::Err {
    let k = detail_fs_lock_at(lock);
    lock = aukio::FileLock {};
    if k < 0 { return aukio::Err.Invalid; }
    var e = aukio::Err.Invalid;
    var p: u8[>..] = [];
    if aukio::detail_fs_form(path, p) {
        let r = aukio_sys::fs_lock_remove(detail_fs_locks[k], p[..]);
        e = if r == 0 { aukio::Err.Ok } else if r == detail_FS_GONE { aukio::Err.NotFound } else { detail_fs_err(r) };
    }
    detail_fs_lock_drop(k);
    return e;
}

// Who besides the calling user may change what is at a path, as `aukio::path_owner` finds it.
enum Owner {
    // The calling user owns it and no one else may write to it (see `aukio::path_owner` for what each system checks).
    Private,
    // The calling user owns it, but someone else may write to it, or change, delete or rename what is in it.
    Shared,
    // Someone else owns it.
    Other,
    // It could not be established: a link (whose own permissions mean nothing), an access list this call cannot read,
    // a file system whose owners and modes are not its own (network, Windows or FAT drives, FUSE), a process whose
    // user the system cannot name (an unmapped user namespace), or on Linux an owner this user namespace does not map
    // (since 0.9.1; before, `Other`).
    Unknown,
    // The system owns it (root on Linux and macOS; SYSTEM, the Administrators group or TrustedInstaller on Windows) and
    // no one else may write to it, by the same test as `Private` (since 0.9.0; before, `Other`).
    System,
    // The system owns it, but someone else may write to it, or change, delete or rename what is in it (`/tmp`; since
    // 0.9.0; before, `Other`). `OwnerInfo.sticky` says whether others may only add to such a folder.
    SystemShared,
}

// The result of `aukio::path_owner`: `err` is `Err.Ok` unless the path could not be looked at; then `kind` is what is
// there (as `aukio::path_kind` says) and `owner` who may change it, `Owner.Unknown` when nothing is there. `sticky` is
// true only for a folder shown to let others add entries but not remove or rename those of anyone else (see
// `aukio::path_owner`); never when `owner` is `Other` (an owner may remove anything in a folder of theirs) or `Unknown`;
// false whenever it cannot be shown.
struct OwnerInfo { err: Err, kind: PathKind, owner: Owner, sticky: bool = false }

// Who owns `path` and whether anyone else may write to it, without following a link at the path
// (links in its parent folders are followed, as with any path; the path forms are those of `aukio::detail_fs_form`). It
// answers for the entry itself only: someone who may write to a parent folder can still rename it away and put
// something else there, so a caller that must trust a whole path checks each folder on the way down from one it trusts.
// `Private` is a snapshot of the owner, mode and access list at the time of the call: another process may change them
// right after, and a process that opened a file for writing while it was writable keeps that access.
//
// `System` and `SystemShared` are the same test for an entry the system owns (uid 0 on Linux and macOS; SYSTEM, the
// Administrators group or TrustedInstaller on Windows) in place of the caller: `System` when no one but the system and
// the caller may write to it, `SystemShared` when someone else may. Any other owner is `Other`, whatever the
// permissions. When the caller is root, root's entries are the caller's: `Private` or `Shared`. On Linux uid 0 is the
// system only in the initial user namespace (/proc/self/ns/user is the initial one on nsfs, and /proc/self/uid_map on
// procfs maps 0 to 0); in any other, such as a rootless container whose 0 is an ordinary host user, or when that
// cannot be read, an entry of uid 0 that is not the caller's is `Unknown`. The caller's own entries are judged the
// same in any namespace. Outside the initial user namespace an entry owned by the overflow uid
// (/proc/sys/kernel/overflowuid on procfs, else 65534) is `Unknown` (since 0.9.1): it stands for any owner the
// namespace does not map, the host's root included (toolbox, distrobox, rootless podman, bwrap, flatpak).
//
// `sticky` says whether a folder whose owner is the caller or the system lets anyone else at most add entries to it,
// not remove or rename those of others: on Linux and macOS when the folder has the sticky bit (S_ISVTX, as on `/tmp`:
// only an entry's owner, the folder's owner and root may then remove or rename it); on Windows when someone else may
// write to it (`Shared` or `SystemShared`) and every allowing entry of its access list that applies to the folder
// itself (not one for new children only) and names anyone but the caller and the system grants nothing beyond listing
// it, adding a file or subfolder, traversing it, reading or writing its attributes and extended attributes, and reading
// its permissions (`C:\` and `C:\ProgramData` are, on GitHub's Windows runners): FILE_DELETE_CHILD, DELETE, WRITE_DAC,
// WRITE_OWNER, ACCESS_SYSTEM_SECURITY, MAXIMUM_ALLOWED, GENERIC_WRITE, GENERIC_ALL or any other right, a missing list,
// an allowing entry of a kind this call does not read, or a list it cannot read make it not sticky. Others may still
// remove an entry of a sticky folder that itself lets them (its own access list on Windows), which its own `path_owner`
// shows. `sticky` is false for files, links, `Other` and `Unknown`.
//
// A folder is not private when what is created in it would not be: an access-list entry that only passes on to new
// children and lets anyone else write (a Linux default access list, an inheritable `allow` entry on macOS or Windows)
// makes it `Shared` too.
//
// On Linux the answer comes from one `fstat` of a descriptor opened without following a link (O_PATH, which needs no
// permission on the entry): `Private` when the effective user owns it and its mode gives no write permission to group
// or others. A POSIX access list cannot widen that: with one, the group bits are the list's mask, which bounds every
// named user and group. A folder's default access list is read from the folder opened again for reading, when that is
// the same folder, or else (a folder the caller may not read) through the descriptor's /proc/self/fd entry, used only
// when it is that very folder before and after the read; otherwise the folder is `Unknown`. The answer is `Unknown` on
// a file system other than ext2, ext3, ext4, xfs, btrfs, tmpfs, f2fs, zfs or bcachefs (`fstatfs` of the same
// descriptor): network file systems (NFS, CIFS), the Windows drives of WSL (`/mnt/c`), FAT, exFAT and NTFS drives and
// FUSE file systems report owners and modes that the server or the mount options make up, so a home folder on NFS is
// `Unknown`. So is overlayfs, whose lower layers may be any of those (inside a container whose root is an overlay,
// paths there are `Unknown`; keep what must be checked on a volume of a listed type). It is `Unknown` too when the
// effective user is the overflow user (/proc/sys/kernel/overflowuid, which an unmapped user namespace runs as). On macOS, which has no
// O_PATH, the owner and mode come from one `getattrlistat` that does not follow a link, and the extended access list
// (`acl_get_link_np`) is read too: an `allow` entry that grants anyone but the caller any right other than reading,
// listing, searching or executing makes it `Shared` (`deny` entries, such as the `everyone deny delete` of a home
// folder, never do); the file id is read before and after, and a path that changed meanwhile is `Unknown`. It is
// `Unknown` on a volume mounted to ignore ownership or of a type other than apfs or hfs (`statfs`). On Windows the
// entry is opened without following a reparse point and its owner and access list are read (`GetSecurityInfo`):
// `Other` unless the owner is the user of the process's token or its default owner (the Administrators group for an
// elevated administrator), or the system; `Shared` when the list is missing (anyone may do anything) or an allowing
// entry grants a right to write, append, delete, change attributes or permissions, or take ownership to anyone but the
// token's user and default owner, SYSTEM, the Administrators group, TrustedInstaller, OWNER RIGHTS or, in an entry for
// new children only, CREATOR OWNER
// (administrators and SYSTEM can take anything on Windows, as root can elsewhere); `Unknown` when the list holds an
// allowing entry of a kind this call does not read, or the volume keeps no access lists (FAT, exFAT). A link (on
// Windows any reparse point) is reported as `PathKind.Link` with `Owner.Unknown`.
fn aukio::path_owner(path: const u8[:]) -> aukio::OwnerInfo {
    var p: u8[>..] = [];
    if !aukio::detail_fs_form(path, p) {
        return aukio::OwnerInfo { aukio::Err.Invalid, aukio::PathKind.Missing, aukio::Owner.Unknown };
    }
    if !aukio_sys::fs_ready() {
        return aukio::OwnerInfo { aukio::Err.Unsupported, aukio::PathKind.Missing, aukio::Owner.Unknown };
    }
    let r = aukio_sys::fs_owner(p[..]);
    if r < 0 { return aukio::OwnerInfo { detail_fs_err(r), aukio::PathKind.Missing, aukio::Owner.Unknown }; }
    return aukio::detail_owner_info(r);
}

// Reads the target of the link at `path` into `out` (appended), without following anything: one link, as stored,
// which may be relative to the folder the link is in, may name another link, or may name nothing at all. The path forms
// are those of `aukio::detail_fs_form`, so `link/` is the link itself; links in its parent folders are followed, as
// with any path. `Err.NotFound` when nothing is at the path, `Err.Invalid` when what is there is not a link (or the
// path is not a valid one), `Err.Unsupported` when it is a link whose target this call cannot report whole: longer than
// `aukio::LINK_MAX` bytes (never cut short), or on Windows a reparse point that is neither a symbolic link nor a junction
// (a cloud placeholder, an app execution alias, a deduplicated file, a WSL link), whose data is not a path; or the
// failure. `out` is left as it was on any error.
//
// On Windows the target is the link's substitute name, the one the system follows (not its print name): a relative
// symbolic link's as stored, with `\` as the separator; an absolute one's or a junction's with the `\??\` prefix of the
// object manager turned back into a Win32 path (`C:\dir`, `\\server\share` for `\??\UNC\`, `\\?\Volume{...}\` for a
// volume). A substitute name in any other form is `Err.Unsupported`. Text that is not valid UTF-16 is
// `Err.Unsupported` too.
fn aukio::read_link(path: const u8[:], out: u8[>..]&) -> aukio::Err {
    var p: u8[>..] = [];
    if !aukio::detail_fs_form(path, p) { return aukio::Err.Invalid; }
    if !aukio_sys::fs_ready() { return aukio::Err.Unsupported; }
    var target: u8[>..] = [];
    let r = aukio_sys::fs_read_link(p[..], target);
    if r == detail_FS_GONE { return aukio::Err.NotFound; }
    if r == detail_FS_NOT_LINK { return aukio::Err.Invalid; }
    if r == detail_FS_LINK_UNSUP || target.len > LINK_MAX { return aukio::Err.Unsupported; }
    if r < 0 { return detail_fs_err(r); }
    out.append(target[..]);
    return aukio::Err.Ok;
}

// The UTF-16 text `units` (little-endian bytes) as UTF-8, appended to `out`; false, with `out` as it was, when it is
// not valid UTF-16 (an odd length or an unpaired surrogate).
fn detail_utf16_text(units: const u8[:], out: u8[>..]&) -> bool {
    if units.len % 2 != 0 { return false; }
    var text: u8[>..] = [];
    var at = 0;
    while at < units.len {
        var c: i64 = units[at] | ((units[at + 1] as i64) << 8);
        at += 2;
        if c >= 56320 && c < 57344 { return false; }
        if c >= 55296 && c < 56320 {
            if at + 2 > units.len { return false; }
            let d: i64 = units[at] | ((units[at + 1] as i64) << 8);
            if d < 56320 || d >= 57344 { return false; }
            at += 2;
            c = 65536 + ((c - 55296) << 10) + (d - 56320);
        }
        if c < 128 {
            text.push(c as u8);
        } else if c < 2048 {
            text.push((192 | (c >> 6)) as u8);
            text.push((128 | (c & 63)) as u8);
        } else if c < 65536 {
            text.push((224 | (c >> 12)) as u8);
            text.push((128 | ((c >> 6) & 63)) as u8);
            text.push((128 | (c & 63)) as u8);
        } else {
            text.push((240 | (c >> 18)) as u8);
            text.push((128 | ((c >> 12) & 63)) as u8);
            text.push((128 | ((c >> 6) & 63)) as u8);
            text.push((128 | (c & 63)) as u8);
        }
    }
    out.append(text[..]);
    return true;
}

// The target of a Windows reparse point from its data (`FSCTL_GET_REPARSE_POINT`: the tag, the data length, then for a
// symbolic link or a junction the offsets and lengths of the substitute and print names, a symbolic link's flags, and
// the names), appended to `out` as `aukio::read_link` describes: 0, or detail_FS_LINK_UNSUP for any other tag, a
// relative name that is not a symbolic link's, or data not in that form.
fn aukio::detail_reparse_target(data: const u8[:], out: u8[>..]&) -> i64 {
    if data.len < 16 { return detail_FS_LINK_UNSUP; }
    var tag: u32 = 0;
    for i in 4 { tag = tag | ((data[i] as u32) << (8 * i)); }
    // IO_REPARSE_TAG_SYMLINK and IO_REPARSE_TAG_MOUNT_POINT (a junction or a volume mount point).
    let link = tag == 2684354572;
    if !link && tag != 2684354563 { return detail_FS_LINK_UNSUP; }
    let base = if link { 20 } else { 16 };
    let length: i64 = data[4] | ((data[5] as i64) << 8);
    if base > data.len || 8 + length > data.len { return detail_FS_LINK_UNSUP; }
    let off: i64 = data[8] | ((data[9] as i64) << 8);
    let n:   i64 = data[10] | ((data[11] as i64) << 8);
    if base + off + n > 8 + length { return detail_FS_LINK_UNSUP; }
    var relative = false;
    if link { relative = data[16] & 1 != 0; }
    var name: u8[>..] = [];
    if !detail_utf16_text(data[base + off..base + off + n], name) || name.len == 0 { return detail_FS_LINK_UNSUP; }
    if relative {
        out.append(name[..]);
        return 0;
    }
    if name.len < 4 || name[..4] != "\\??\\" { return detail_FS_LINK_UNSUP; }
    let rest = name[4..];
    if rest.len >= 4 && rest[..4] == "UNC\\" {
        out.append("\\\\");
        out.append(rest[4..]);
    } else if rest.len >= 2 && rest[1] == ':' && ((rest[0] >= 'A' && rest[0] <= 'Z') || (rest[0] >= 'a' && rest[0] <= 'z'))
        && (rest.len == 2 || rest[2] == '\\') {
        out.append(rest);
    } else {
        out.append("\\\\?\\");
        out.append(rest);
    }
    return 0;
}

// Backend ownership codes, as `aukio_sys::fs_owner` reports them in the low three bits (the kind code times 16 above
// them, and OWN_STICKY for a folder shown to be sticky).
let detail_OWN_PRIVATE:       i64 = 0;
let detail_OWN_SHARED:        i64 = 1;
let detail_OWN_OTHER:         i64 = 2;
let detail_OWN_UNKNOWN:       i64 = 3;
let detail_OWN_SYSTEM:        i64 = 4;
let detail_OWN_SYSTEM_SHARED: i64 = 5;
let detail_OWN_STICKY:        i64 = 8;

// The verdict for an entry the system owns, given the verdict of the same test for the caller's own: OWN_SYSTEM for
// OWN_PRIVATE, OWN_SYSTEM_SHARED for OWN_SHARED, OWN_UNKNOWN for anything else.
fn aukio::detail_system(verdict: i64) -> i64 {
    if verdict == detail_OWN_PRIVATE { return detail_OWN_SYSTEM; }
    if verdict == detail_OWN_SHARED { return detail_OWN_SYSTEM_SHARED; }
    return detail_OWN_UNKNOWN;
}

// The `OwnerInfo` for a backend's answer `r` (not negative): the kind code times 16, plus the ownership code, plus
// OWN_STICKY. An ownership code it does not know is `Unknown`, and `sticky` holds only on a folder whose owner is the
// caller or the system.
fn aukio::detail_owner_info(r: i64) -> aukio::OwnerInfo {
    let k = r / 16;
    let o = (r % 16) & 7;
    var kind = aukio::PathKind.Missing;
    if k == 1 { kind = aukio::PathKind.File; }
    if k == 2 { kind = aukio::PathKind.Folder; }
    if k == 3 { kind = aukio::PathKind.Link; }
    if k == 4 { kind = aukio::PathKind.Other; }
    var owner = aukio::Owner.Unknown;
    if k == 1 || k == 2 || k == 4 {
        if o == detail_OWN_PRIVATE { owner = aukio::Owner.Private; }
        if o == detail_OWN_SHARED { owner = aukio::Owner.Shared; }
        if o == detail_OWN_OTHER { owner = aukio::Owner.Other; }
        if o == detail_OWN_SYSTEM { owner = aukio::Owner.System; }
        if o == detail_OWN_SYSTEM_SHARED { owner = aukio::Owner.SystemShared; }
    }
    let sticky = k == 2 && (r % 16) & detail_OWN_STICKY != 0 && o != detail_OWN_UNKNOWN && o != detail_OWN_OTHER
        && o <= detail_OWN_SYSTEM_SHARED;
    return aukio::OwnerInfo { aukio::Err.Ok, kind, owner, sticky };
}

// For tests: when not zero, the Linux file-system type (`f_type`) `aukio::path_owner` uses instead of the real one.
var detail_fs_type_test: i64 = 0;

// Whether Windows path `path` names only a root folder, trailing separators aside: `\`, `X:\`, `\\server\share`,
// `\\?\X:\`, `\\.\X:\`, `\\?\UNC\server\share`, `\\?\Volume{...}` or `\\?\GLOBALROOT\Device\<name>` (either separator).
// Such a root is opened with its trailing backslash: without it, `\\?\X:`, `\\?\Volume{...}` and a `GLOBALROOT` device
// name the volume device, and a share is not its root folder. Other device-namespace paths are not roots.
fn aukio::detail_win_root(path: const u8[:]) -> bool {
    var end = path.len;
    while end > 1 && (path[end - 1] == '/' || path[end - 1] == '\\') { end -= 1; }
    let p = path[..end];
    if p.len == 1 { return p[0] == '/' || p[0] == '\\'; }
    if p.len == 2 && p[1] == ':' { return end < path.len && detail_drive_letter(p[0]); }
    if p.len < 2 || !detail_win_sep(p[0]) || !detail_win_sep(p[1]) { return false; }
    // `\\?\` and `\\.\` paths; else `\\server\share`.
    if p.len >= 4 && (p[2] == '?' || p[2] == '.') && detail_win_sep(p[3]) {
        let rest = p[4..];
        if rest.len == 2 && rest[1] == ':' && detail_drive_letter(rest[0]) { return true; }
        if rest.len > 8 && rest[..7] == "Volume{" && rest[rest.len - 1] == '}' {
            for c in rest[7..rest.len - 1] { if detail_win_sep(c) { return false; } }
            return true;
        }
        if rest.len > 4 && (rest[..4] == "UNC\\" || rest[..4] == "UNC/") { return detail_win_names(rest[4..]) == 2; }
        if rest.len > 18 && (rest[..18] == "GLOBALROOT\\Device\\" || rest[..18] == "GLOBALROOT/Device/") {
            return detail_win_names(rest[18..]) == 1;
        }
        return false;
    }
    return detail_win_names(p[2..]) == 2;
}

// `aukio::detail_win_root` for a path in UTF-16 (little-endian bytes), such as the whole path `GetFullPathNameW`
// resolved: whether it names a root and so keeps its trailing separator. Units outside ASCII count as a name's
// character; an odd byte at the end is ignored.
fn aukio::detail_win_root_wide(path: const u8[:]) -> bool {
    var narrow: u8[>..] = [];
    var k = 0;
    while k + 1 < path.len {
        narrow.push(if path[k + 1] == 0 && path[k] < 128 && path[k] != 0 { path[k] } else { 'x' });
        k += 2;
    }
    return aukio::detail_win_root(narrow[..]);
}

fn detail_win_sep(c: u8) -> bool { return c == '/' || c == '\\'; }

fn detail_drive_letter(c: u8) -> bool { return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z'); }

// How many names `text` holds between single separators, or -1 when one is empty (two separators in a row, or one at
// either end).
fn detail_win_names(text: const u8[:]) -> i64 {
    if text.len == 0 { return -1; }
    var n = 1;
    var run = 0;
    for c in text {
        if detail_win_sep(c) {
            if run == 0 { return -1; }
            n += 1;
            run = 0;
        } else {
            run += 1;
        }
    }
    return if run == 0 { -1 } else { n };
}

// Whether a Linux `uid_map` (lines of inner start, outer start and count) maps uid 0 to uid 0: its line that starts at
// inner 0 starts at outer 0 with a count of at least 1. False for a map out of form.
fn aukio::detail_uid_map_root(map: const u8[:]) -> bool {
    var root = false;
    var good = true;
    each_split(map, '\n') {
        var nums: i64[3] = [0; 3];
        var n = 0;
        var digits = 0;
        var k = 0;
        while k <= it.len {
            let c = if k < it.len { it[k] } else { ' ' };
            if c >= '0' && c <= '9' {
                if n < 3 { nums[n] = nums[n] * 10 + (c - '0'); }
                digits += 1;
                if digits > 10 { good = false; }
            } else if c == ' ' || c == '\t' {
                if digits > 0 { n += 1; }
                digits = 0;
            } else {
                good = false;
            }
            k += 1;
        }
        if n != 0 && n != 3 { good = false; }
        if n == 3 && nums[0] == 0 && nums[1] == 0 && nums[2] >= 1 { root = true; }
    };
    return good && root;
}

// Whether Linux file-system type `magic` (`statfs.f_type`) is a local POSIX file system whose owners and modes are its
// own: ext2/3/4, xfs, btrfs, tmpfs, f2fs, zfs and bcachefs. Not overlayfs: it reports the owners and modes of its
// layers, and a lower layer may be any file system (WSL's Windows drives included), which the mount's own type does
// not say and its mount options name only as paths of the namespace that mounted it.
fn aukio::detail_linux_fs_local(magic: i64) -> bool {
    return magic == 61267 || magic == 1481003842 || magic == 2435016766 || magic == 16914836 || magic == 4076150800
        || magic == 801189825 || magic == 3393526350;
}

// Whether a macOS volume of type `name` (`statfs.f_fstypename`) with mount flags `flags` keeps owners of its own:
// apfs or hfs, not mounted with MNT_IGNORE_OWNERSHIP.
fn aukio::detail_mac_fs_local(name: const u8[:], flags: u32) -> bool {
    return (name == "apfs" || name == "hfs") && flags & 2097152 == 0;
}

// The verdict on a Linux default access list (`system.posix_acl_default`, version 2: a 4-byte header, then 8-byte
// entries of tag, permissions and id) for user `uid`: OWN_SHARED when what it gives new children lets anyone but
// `uid` write (others, the owning group, or a named user or group, as the mask allows), OWN_PRIVATE when not,
// OWN_UNKNOWN when it is not in that form.
fn aukio::detail_posix_acl(acl: const u8[:], uid: i64) -> i64 {
    if acl.len < 4 || (acl.len - 4) % 8 != 0 || acl[0] != 2 || acl[1] != 0 || acl[2] != 0 || acl[3] != 0 {
        return detail_OWN_UNKNOWN;
    }
    var masked = true;
    var group_write = false;
    var other_write = false;
    var at = 4;
    while at < acl.len {
        let tag:  i64 = acl[at] | ((acl[at + 1] as i64) << 8);
        let perm: i64 = acl[at + 2] | ((acl[at + 3] as i64) << 8);
        var id: i64 = 0;
        for i in 4 { id = id | ((acl[at + 4 + i] as i64) << (8 * i)); }
        let w = perm & 2 != 0;
        // ACL_USER_OBJ 1, ACL_USER 2, ACL_GROUP_OBJ 4, ACL_GROUP 8, ACL_MASK 16, ACL_OTHER 32.
        if tag == 16 { masked = w; }
        else if tag == 32 { other_write = other_write || w; }
        else if (tag == 2 && id != uid) || tag == 4 || tag == 8 { group_write = group_write || w; }
        else if tag != 1 && tag != 2 { return detail_OWN_UNKNOWN; }
        at += 8;
    }
    return if other_write || (group_write && masked) { detail_OWN_SHARED } else { detail_OWN_PRIVATE };
}

// Whether `name` is one of the rights a macOS access-list entry may grant that only read, list, search or execute.
fn detail_acl_read_right(name: const u8[:]) -> bool {
    return name == "read" || name == "list" || name == "search" || name == "execute" || name == "readattr"
        || name == "readextattr" || name == "readsecurity";
}

// The verdict on macOS's text form of an extended access list (`acl_to_text`) for user `uid`: OWN_PRIVATE when no
// entry allows anyone but `uid` a right beyond reading, OWN_SHARED when one does, OWN_UNKNOWN when a line is not in the
// expected form. Each entry line is `user|group:<uuid>:<name>:<id>:allow|deny[,<flags>]:<rights>`; the header line
// starts with `!#acl`. Entries that pass on to children (`file_inherit`, `directory_inherit`, `only_inherit`) count:
// a folder whose new children someone else may write is not private.
fn aukio::detail_acl_text(text: const u8[:], uid: i64) -> i64 {
    var verdict = detail_OWN_PRIVATE;
    each_split(text, '\n') {
        let entry = it;
        if entry.len > 0 && !(entry.len >= 5 && entry[..5] == "!#acl") && verdict != detail_OWN_UNKNOWN {
            // Six fields separated by ':'.
            var starts: i64[8] = [0; 8];
            var n = 1;
            for k in entry.len {
                if entry[k] == ':' {
                    if n < 8 { starts[n] = k + 1; }
                    n += 1;
                }
            }
            if n != 6 {
                verdict = detail_OWN_UNKNOWN;
            } else {
                let tag = entry[..starts[1] - 1];
                let id = entry[starts[3]..starts[4] - 1];
                let how = entry[starts[4]..starts[5] - 1];
                let rights = entry[starts[5]..];
                var allow = false;
                var deny = false;
                each_split(how, ',') {
                    if it == "allow" { allow = true; }
                    if it == "deny" { deny = true; }
                };
                var own = false;
                if tag == "user" && id.len > 0 {
                    var v: i64 = 0;
                    var digits = true;
                    for b in id {
                        if b < '0' || b > '9' { digits = false; } else { v = v * 10 + (b - '0'); }
                    }
                    own = digits && v == uid;
                }
                if allow == deny || (tag != "user" && tag != "group") {
                    verdict = detail_OWN_UNKNOWN;
                } else if allow && !own {
                    each_split(rights, ',') { if it.len > 0 && !detail_acl_read_right(it) { verdict = detail_OWN_SHARED; } };
                }
            }
        }
    };
    return verdict;
}

// The well-known Windows SIDs that may write anything anyway: SYSTEM (S-1-5-18), the Administrators group
// (S-1-5-32-544), TrustedInstaller (S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464, the service that
// owns the system's own files) and OWNER RIGHTS (S-1-3-4), in binary form; and CREATOR OWNER (S-1-3-0), which an entry
// passed on to a new child names the child's creator with.
let detail_SID_SYSTEM: u8[12] = [1, 1, 0, 0, 0, 0, 0, 5, 18, 0, 0, 0];
let detail_SID_ADMINS: u8[16] = [1, 2, 0, 0, 0, 0, 0, 5, 32, 0, 0, 0, 32, 2, 0, 0];
let detail_SID_INSTALLER: u8[32] = [1, 6, 0, 0, 0, 0, 0, 5, 80, 0, 0, 0, 181, 137, 251, 56, 25, 132, 194, 203, 92, 108, 35,
    109, 87, 0, 119, 110, 192, 2, 100, 135];
let detail_SID_OWNER_RIGHTS:  u8[12] = [1, 1, 0, 0, 0, 0, 0, 3, 4, 0, 0, 0];
let detail_SID_CREATOR_OWNER: u8[12] = [1, 1, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0];

// Whether the binary SID `sid` is the system on Windows, as an owner: SYSTEM, the Administrators group or
// TrustedInstaller.
fn aukio::detail_sid_system(sid: const u8[:]) -> bool {
    return sid == detail_SID_SYSTEM[..] || sid == detail_SID_ADMINS[..] || sid == detail_SID_INSTALLER[..];
}

// Whether an allowing entry for `sid` grants rights only to the caller (`mine`) or the system: `sid` is one of `mine`,
// the system (`aukio::detail_sid_system`), OWNER RIGHTS, or, in an entry for new children only, CREATOR OWNER.
fn detail_sid_trusted(sid: const u8[:], mine: const u8[:], only_children: bool) -> bool {
    return aukio::detail_sid_in(sid, mine) || aukio::detail_sid_system(sid) || sid == detail_SID_OWNER_RIGHTS[..]
        || (only_children && sid == detail_SID_CREATOR_OWNER[..]);
}

// The length of the binary SID at `at` in `b`, or 0 when it does not fit.
fn detail_sid_len(b: const u8[:], at: i64) -> i64 {
    if at + 8 > b.len { return 0; }
    let n = 8 + 4 * (b[at + 1] as i64);
    return if at + n <= b.len { n } else { 0 };
}

// Whether the binary SID `sid` is one of `list`, binary SIDs one after another.
fn aukio::detail_sid_in(sid: const u8[:], list: const u8[:]) -> bool {
    var at = 0;
    while at < list.len {
        let n = detail_sid_len(list, at);
        if n == 0 { return false; }
        if list[at..at + n] == sid { return true; }
        at += n;
    }
    return false;
}

// The rights of a Windows access mask that change an entry or what is in it: FILE_WRITE_DATA, FILE_APPEND_DATA,
// FILE_WRITE_EA, FILE_DELETE_CHILD, FILE_WRITE_ATTRIBUTES, DELETE, WRITE_DAC, WRITE_OWNER, MAXIMUM_ALLOWED,
// GENERIC_ALL and GENERIC_WRITE.
let detail_WIN_WRITE_RIGHTS: u32 = 2 | 4 | 16 | 64 | 256 | 65536 | 262144 | 524288 | 33554432 | 268435456 | 1073741824;

// The verdict on a Windows access list in binary form (`acl`, the ACL header and its entries) given the SIDs that may
// write (`mine`, binary SIDs one after another; SYSTEM, Administrators, TrustedInstaller and OWNER RIGHTS always may): OWN_PRIVATE when
// no allowing entry grants a write right to another SID, OWN_SHARED when one does (an entry passed on to new children
// only counts too, unless it is for CREATOR OWNER, who is then whoever creates the child), OWN_UNKNOWN when the list
// cannot be read or holds an allowing entry of a kind this does not read. Denying, audit and label entries never widen
// anything and are skipped.
fn aukio::detail_acl_bytes(acl: const u8[:], mine: const u8[:]) -> i64 {
    if acl.len < 8 { return detail_OWN_UNKNOWN; }
    let size:  i64 = acl[2] | ((acl[3] as i64) << 8);
    let count: i64 = acl[4] | ((acl[5] as i64) << 8);
    if size > acl.len || size < 8 { return detail_OWN_UNKNOWN; }
    var at = 8;
    var verdict = detail_OWN_PRIVATE;
    var e = 0;
    while e < count {
        e += 1;
        if at + 8 > size { return detail_OWN_UNKNOWN; }
        let kind = acl[at];
        let flags = acl[at + 1];
        let ace: i64 = acl[at + 2] | ((acl[at + 3] as i64) << 8);
        if ace < 8 || at + ace > size { return detail_OWN_UNKNOWN; }
        var mask: u32 = 0;
        for i in 4 { mask = mask | ((acl[at + 4 + i] as u32) << (8 * i)); }
        // INHERIT_ONLY_ACE: passed on to children only.
        let only_children = flags & 8 != 0;
        let writes = mask & detail_WIN_WRITE_RIGHTS != 0;
        if kind == 0 || kind == 9 {
            // ACCESS_ALLOWED_ACE and ACCESS_ALLOWED_CALLBACK_ACE: the SID follows the mask.
            let entry = acl[at..at + ace];
            let n = detail_sid_len(entry, 8);
            if n == 0 { return detail_OWN_UNKNOWN; }
            if writes && !detail_sid_trusted(entry[8..8 + n], mine, only_children) { verdict = detail_OWN_SHARED; }
        } else if kind == 5 || kind == 11 {
            // Object entries (directory-service objects): not read here; an allowing one that writes is not trusted.
            if writes { verdict = detail_OWN_SHARED; }
        } else if kind == 4 || kind > 21 {
            // ACCESS_ALLOWED_COMPOUND_ACE (a server's impersonation entry) and unknown kinds: not read here.
            return detail_OWN_UNKNOWN;
        }
        at += ace;
    }
    return verdict;
}

// The rights a Windows access mask may grant someone else on a folder that is still sticky (`OwnerInfo.sticky`):
// listing it, adding a file or a subfolder, reading and writing the folder's own attributes and extended attributes,
// traversing it, reading its permissions, waiting on it, and the generic read and execute rights. Not FILE_DELETE_CHILD
// (removing any entry), DELETE, WRITE_DAC, WRITE_OWNER (giving oneself any right), ACCESS_SYSTEM_SECURITY,
// MAXIMUM_ALLOWED, GENERIC_ALL or GENERIC_WRITE, nor any bit not named here.
let detail_WIN_ADD_RIGHTS: u32 = 1 | 2 | 4 | 8 | 16 | 32 | 128 | 256 | 131072 | 1048576 | 536870912 | 2147483648;

// Whether a Windows folder's access list in binary form (as for `aukio::detail_acl_bytes`) lets anyone but `mine` and
// the system only add entries: every allowing entry that applies to the folder itself (not one for new children only)
// and names someone else grants nothing beyond `detail_WIN_ADD_RIGHTS`. Removing or renaming an entry of a folder needs
// DELETE on the entry or FILE_DELETE_CHILD on the folder, so others may then remove only entries that grant them DELETE
// themselves. False when the list cannot be read or holds an allowing entry of a kind this does not read.
fn aukio::detail_acl_sticky(acl: const u8[:], mine: const u8[:]) -> bool {
    if acl.len < 8 { return false; }
    let size:  i64 = acl[2] | ((acl[3] as i64) << 8);
    let count: i64 = acl[4] | ((acl[5] as i64) << 8);
    if size > acl.len || size < 8 { return false; }
    var at = 8;
    var e = 0;
    while e < count {
        e += 1;
        if at + 8 > size { return false; }
        let kind = acl[at];
        let flags = acl[at + 1];
        let ace: i64 = acl[at + 2] | ((acl[at + 3] as i64) << 8);
        if ace < 8 || at + ace > size { return false; }
        var mask: u32 = 0;
        for i in 4 { mask = mask | ((acl[at + 4 + i] as u32) << (8 * i)); }
        let only_children = flags & 8 != 0;
        if kind == 0 || kind == 9 {
            let entry = acl[at..at + ace];
            let n = detail_sid_len(entry, 8);
            if n == 0 { return false; }
            if !only_children && mask & ~detail_WIN_ADD_RIGHTS != 0 && !detail_sid_trusted(entry[8..8 + n], mine, false) {
                return false;
            }
        } else if kind == 4 || kind == 5 || kind == 11 || kind > 21 {
            // Allowing entries this does not read.
            return false;
        }
        at += ace;
    }
    return true;
}

// A folder opened with `aukio::open_folder`: its descriptor (handle on Windows) and the number of that opening, as
// with `FileLock`, so a copy of a folder already closed is never used. `Folder {}` is no folder.
struct Folder { handle: i64 = -1, id: i64 = 0 }

// The result of `aukio::open_folder`: `Err.Ok` and the folder; `Err.NotFound` when nothing is at the path;
// `Err.Invalid` when what is there is not a folder (a link to one included); or the failure.
struct OpenedFolder { err: Err, folder: Folder }

// The result of `aukio::read_folder`: `Err.Ok` or the failure (`Err.NotFound` when the folder was removed after it was
// opened), how many names this call appended, and whether the listing has ended (no further call finds more).
struct Listing { err: Err, names: i64, ended: bool }

// The open folders: pairs of descriptor and opening number, as for locks.
var detail_fs_folders:   i64[>..] = [];
var detail_fs_folder_id: i64      = 0;
var detail_fs_lnames:    u8[>..]  = [];
var detail_fs_lbounds:   i64[>..] = [];

fn detail_fs_folder_at(f: aukio::Folder) -> i64 {
    if f.handle < 0 || f.id <= 0 { return -1; }
    var k = 0;
    while k < detail_fs_folders.len {
        if detail_fs_folders[k] == f.handle && detail_fs_folders[k + 1] == f.id { return k; }
        k += 2;
    }
    return -1;
}

// Opens the folder at `path` for listing it a bounded piece at a time with `aukio::read_folder`, never following a
// link at the path (links in its parent folders are followed): a link, even to a folder, is `Err.Invalid`. Close it
// with `aukio::close_folder`. Unlike `aukio::remove_tree`, it lists a mount point too.
fn aukio::open_folder(path: const u8[:]) -> aukio::OpenedFolder {
    var p: u8[>..] = [];
    if !aukio::detail_fs_form(path, p) { return aukio::OpenedFolder { aukio::Err.Invalid, aukio::Folder {} }; }
    if !aukio_sys::fs_ready() { return aukio::OpenedFolder { aukio::Err.Unsupported, aukio::Folder {} }; }
    let h = aukio_sys::fs_open_folder(p[..]);
    if h == detail_FS_GONE { return aukio::OpenedFolder { aukio::Err.NotFound, aukio::Folder {} }; }
    if h == detail_FS_NOT_FOLDER { return aukio::OpenedFolder { aukio::Err.Invalid, aukio::Folder {} }; }
    if h < 0 { return aukio::OpenedFolder { detail_fs_err(h), aukio::Folder {} }; }
    detail_fs_folder_id += 1;
    detail_fs_folders.push(h);
    detail_fs_folders.push(detail_fs_folder_id);
    return aukio::OpenedFolder { aukio::Err.Ok, aukio::Folder { h, detail_fs_folder_id } };
}

// Appends the next names of `folder`'s listing to `names` as UTF-8 (bytes as they are on Linux and macOS), with each
// name's start and end in `bounds`, never `.` or `..`, in the order the file system gives them (not sorted). Each call
// makes exactly one bounded read of the listing from the system, so it appends at most what 4 KiB of the system's
// directory records hold (about 170 names; fewer for long names), and its time does not grow with the size of the
// folder. Call again until `ended`. Names added or removed while a listing is read may or may not appear. A folder that
// is not open is `Err.Invalid`.
fn aukio::read_folder(folder: aukio::Folder&, names: u8[>..]&, bounds: i64[>..]&) -> aukio::Listing {
    let k = detail_fs_folder_at(folder);
    if k < 0 { return aukio::Listing { aukio::Err.Invalid, 0, true }; }
    detail_fs_lnames.clear();
    detail_fs_lbounds.clear();
    let r = aukio_sys::fs_list(detail_fs_folders[k], false, detail_fs_lnames, detail_fs_lbounds);
    if r == detail_FS_GONE { return aukio::Listing { aukio::Err.NotFound, 0, true }; }
    if r < 0 { return aukio::Listing { detail_fs_err(r), 0, true }; }
    var b = 0;
    while b + 1 < detail_fs_lbounds.len {
        bounds.push(names.len);
        aukio_sys::fs_name_text(detail_fs_lnames[detail_fs_lbounds[b]..detail_fs_lbounds[b + 1]], names);
        bounds.push(names.len);
        b += 2;
    }
    return aukio::Listing { aukio::Err.Ok, detail_fs_lbounds.len / 2, r == 0 };
}

// Closes a folder from `aukio::open_folder` and sets `folder` to no folder. One that is not open is ignored.
fn aukio::close_folder(folder: aukio::Folder&) {
    let k = detail_fs_folder_at(folder);
    if k >= 0 {
        aukio_sys::fs_close(detail_fs_folders[k]);
        let last = detail_fs_folders.len - 2;
        detail_fs_folders[k] = detail_fs_folders[last];
        detail_fs_folders[k + 1] = detail_fs_folders[last + 1];
        detail_fs_folders.resize(last);
    }
    folder = aukio::Folder {};
}

// One open folder of the walk: its handle, its own name (bytes `name_off..name_off + name_len` of the walk's path
// store), the names of its current listing chunk (`first..last` in the walk's bounds) and the next one to look at,
// whether its listing reached its end, whether the next read starts the listing again, whether it was listed a second
// time, whether something in it stays (so it cannot be removed), and which name of its chunk is being looked at a
// second time because it changed meanwhile.
struct detail_FsLevel {
    dir:      i64  = -1,
    name_off: i64  = 0,
    name_len: i64  = 0,
    first:    i64  = 0,
    last:     i64  = 0,
    next:     i64  = 0,
    ended:    bool = false,
    restart:  bool = false,
    relisted: bool = false,
    keeps:    bool = false,
    retry:    i64  = -1,
}

// The walk's state, kept in globals so the walk is one flat loop: the open folders, the names of each open folder's
// current chunk (bytes) with their bounds as start and end pairs, and the names of the open folders for reporting a
// path. Only the chunk of each open folder is held, so memory is bounded by the depth, not by the size of a folder.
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

// Drops the chunk of the top folder `level` (its names are the last ones held).
fn detail_fs_drop_chunk(level: i64) {
    let first = detail_fs_levels[level].first;
    detail_fs_names.resize(if first > 0 { detail_fs_bounds[2 * first - 1] } else { 0 });
    detail_fs_bounds.resize(2 * first);
    detail_fs_levels[level].last = first;
    detail_fs_levels[level].next = first;
}

// Reads the next chunk of the top folder `level`'s listing in place of the one used up (one bounded read of the
// backend); at the end of the listing marks it ended. A listing failure is reported, and the folder then stays.
fn detail_fs_read(level: i64, r: aukio::Removed&, failure: u8[:]) {
    detail_fs_drop_chunk(level);
    let restart = detail_fs_levels[level].restart;
    detail_fs_levels[level].restart = false;
    detail_fs_levels[level].retry = -1;
    let l = aukio_sys::fs_list(detail_fs_levels[level].dir, restart, detail_fs_names, detail_fs_bounds);
    detail_fs_levels[level].last = detail_fs_bounds.len / 2;
    if l == 0 { detail_fs_levels[level].ended = true; }
    if l == detail_FS_GONE {
        // Someone else removed it after it was opened: nothing more to read; its name is looked at when it is left.
        detail_fs_levels[level].ended = true;
        detail_fs_levels[level].relisted = true;
    } else if l < 0 {
        // A folder that cannot be listed stays, and so does everything above it.
        detail_fs_levels[level].ended = true;
        detail_fs_levels[level].keeps = true;
        detail_fs_cur.clear();
        detail_fs_fail(r, detail_fs_err(l), detail_fs_cur, failure);
    }
}

// Opens a new level for folder handle `h` named by `detail_fs_cur`; its listing is read when the walk gets to it.
fn detail_fs_push(h: i64) {
    let off = detail_fs_path.len;
    for b in detail_fs_cur { detail_fs_path.push(b); }
    let at = detail_fs_bounds.len / 2;
    detail_fs_levels.push(detail_FsLevel { h, off, detail_fs_cur.len, at, at, at, false, false, false, false, -1 });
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

// The test hook's setting (see `aukio::detail_fs_test_hook`).
var detail_fs_hook_kind: i64     = 0;
var detail_fs_hook_name: u8[>..] = [];
var detail_fs_hook_path: u8[>..] = [];

// A test hook: makes the next `remove_tree` change its own tree at one chosen moment, so a race with another process
// can be tested without timing. `kind` 1 removes the folder named `name` right after the walk opened it, before it is
// listed; 2 replaces the folder named `name`, once the walk has emptied it, with a file at `path`; 3 creates a file at
// `path` inside the folder named `name` once the walk has emptied it. It fires once; 0 clears it. Only for tests.
fn aukio::detail_fs_test_hook(kind: i64, name: const u8[:], path: const u8[:]) {
    detail_fs_hook_kind = kind;
    detail_fs_hook_name.clear();
    detail_fs_hook_name.append(name);
    detail_fs_hook_path.clear();
    detail_fs_hook_path.append(path);
}

// Fires the test hook if it is set for `kind` and the entry `detail_fs_cur` of folder `dir`.
fn detail_fs_hook(kind: i64, dir: i64, device: u64) {
    if detail_fs_hook_kind != kind { return; }
    var text: u8[>..] = [];
    aukio_sys::fs_name_text(detail_fs_cur, text);
    if text != detail_fs_hook_name { return; }
    detail_fs_hook_kind = 0;
    if kind == 1 || kind == 2 {
        let h = aukio_sys::fs_enter(dir, detail_fs_cur, device);
        if h >= 0 { aukio_sys::fs_rmdir(dir, detail_fs_cur, h); }
    }
    if kind == 2 || kind == 3 {
        var lock = aukio::try_lock_file(detail_fs_hook_path).lock;
        aukio::unlock_file(lock);
    }
}

// Removes the file, link or folder at `path`, with everything in a folder, and never follows a link to do it: below
// the root no path is resolved again, every entry is opened relative to its open folder, a link (on Windows any
// reparse point) at any depth, the root included, is removed itself, and a folder is entered only by an open that
// refuses a link at that instant. It never enters a mount point, the root included: on Linux a folder that is the
// root of any mount (bind mounts too) or on another mount than the root's parent, on macOS a mount point or a folder
// on another device, on Windows any reparse point; that counts as a failure (`Err.Unsupported`) and the mount point is
// left. Links in the parent folders of `path` are followed, as with any path: pass a path whose parents only trusted
// users can change.
//
// It removes what the calling user may remove and goes on past what it may not (counted in `failed`, the first
// reported with its relative path in `failure`); the folders above such an entry stay. `limits` bound the work: a call
// deals with at most `max_entries` entries (removed, failed, found gone, or left at the depth limit; entering a folder
// is not counted) and leaves folders deeper than `max_depth`. A call that reaches `max_entries` returns
// `TreeEnd.EntryLimit` only if it removed at least one entry (or found one gone): the tree shrank, and a loop that calls
// again while the result is `EntryLimit` always ends. A call whose limit was filled by entries it could not remove
// returns what it met, `DepthLimit` or else `Failed` with the first failure, and sets `stopped`: entries it did not
// reach may still be removable with a larger limit. Without `stopped`, `DepthLimit` and `Failed` mean the whole tree
// was seen and what is left cannot be removed (within `max_depth`). Entries that keep turning into folders while the
// call removes them can fill the limit too: then it is `Failed` with `Err.Again`.
//
// Another process may remove or replace entries while it works. An entry or folder found gone counts as removed; a
// folder removed after the walk opened it is not a failure; a folder whose name holds something else by the time the
// walk removes it (a file, another folder, new entries) is looked at once more as what it is now. If it changes again,
// or it is the root, the call ends with `stopped` set: `EntryLimit` if it got anywhere, else `Failed` with `Err.Again`
// and that path. So a terminal result without `stopped` is never caused by such a change.
//
// Folders are read a bounded chunk at a time (at most 4 KiB of names, about 170 entries, per read), so one call does at
// most `max_entries` removals plus one folder removal per level it leaves, opens at most `max_entries + max_depth`
// folders, makes about that many folder reads, and holds one descriptor and one chunk (about 8 KiB) per open level,
// whatever the size of a folder. It blocks while it works; in a game loop pass a `max_entries` of a few hundred per
// frame and call it again while it returns `EntryLimit`.
fn aukio::remove_tree(path: const u8[:], limits: aukio::TreeLimits, failure: u8[:]) -> aukio::Removed {
    var r = aukio::Removed { aukio::TreeEnd.Done, 0, 0, aukio::Err.Ok, 0, false };
    var p: u8[>..] = [];
    if !aukio::detail_fs_form(path, p) || limits.max_entries < 1 || limits.max_depth < 0 || limits.max_depth > 1024 {
        r.end = aukio::TreeEnd.Failed;
        r.err = aukio::Err.Invalid;
        return r;
    }
    if !aukio_sys::fs_ready() {
        r.end = aukio::TreeEnd.Failed;
        r.err = aukio::Err.Unsupported;
        return r;
    }
    detail_fs_reset(-1);
    var parent: i64 = -1;
    let root = aukio_sys::fs_root(p[..], parent, detail_fs_cur);
    if root < 0 {
        r.end = aukio::TreeEnd.Failed;
        r.err = detail_fs_err(root);
        detail_fs_reset(parent);
        return r;
    }
    // What the limit counts: every entry removed, failed, found gone, or left at the depth limit, and every folder
    // removed. Entering a folder is free, so a call that stops at the limit has always dealt with at least one entry,
    // however deep the first one is; the descent is bounded by `max_depth` instead.
    var charged: i64  = 0;
    var deep:    bool = false;
    // Entries found gone (removed by someone else meanwhile): like removals, they shrink the tree.
    var vanished: i64  = 0;
    var capped:   bool = false;
    // Set when the tree changed under the call in a way it could not follow to the end: the caller must call again.
    var unsure: bool = false;
    // Every folder entered must be on the root's parent's mount.
    let device = aukio_sys::fs_device(parent);
    // The root itself: a folder to walk, or an entry to remove. An entry that turns into a folder while it is being
    // removed is looked at again, a few times at most.
    var tries = 0;
    loop {
        tries += 1;
        let h = aukio_sys::fs_enter(parent, detail_fs_cur, device);
        if h >= 0 {
            detail_fs_push(h);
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
                detail_fs_fail(r, detail_fs_err(u), detail_fs_cur, failure);
            }
            detail_fs_reset(parent);
            return r;
        }
        r.end = aukio::TreeEnd.Failed;
        detail_fs_fail(r, if h == detail_FS_OTHER_DEVICE { aukio::Err.Unsupported } else { detail_fs_err(h) },
                       detail_fs_cur, failure);
        detail_fs_reset(parent);
        return r;
    }
    while detail_fs_levels.len > 0 {
        let top = detail_fs_levels.len - 1;
        let lv = detail_fs_levels[top];
        if lv.next >= lv.last {
            if !lv.ended {
                // The chunk is used up: read the next one, unless the limit is already reached.
                if charged >= limits.max_entries {
                    capped = true;
                    break;
                }
                detail_fs_read(top, r, failure);
                continue;
            }
            if !lv.keeps && !lv.relisted {
                // It seems empty now: read it once more from the start, for entries added or skipped meanwhile.
                detail_fs_levels[top].relisted = true;
                detail_fs_levels[top].ended = false;
                detail_fs_levels[top].restart = true;
                continue;
            }
            // Done with this folder: remove it unless something in it stays, then go back to its parent.
            detail_fs_drop_chunk(top);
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
                charged += 1;
                detail_fs_hook(2, up, device);
                detail_fs_hook(3, up, device);
                let d = aukio_sys::fs_rmdir(up, detail_fs_cur, lv.dir);
                if d == 0 {
                    r.removed += 1;
                } else if d == detail_FS_GONE {
                    vanished += 1;
                } else if d == detail_FS_NOT_FOLDER || d == detail_FS_NOT_SAME {
                    // It changed after the walk listed it: the folder is gone and something else has its name, or
                    // entries were added to it. Look at the name once more, as whatever it is now; if it changes again,
                    // or it is the root, the call ends with `stopped` so that the caller calls again.
                    if d == detail_FS_NOT_FOLDER { vanished += 1; }
                    let at = if top > 0 { detail_fs_levels[top - 1].next - 1 } else { -1 };
                    if top > 0 && detail_fs_levels[top - 1].retry != at {
                        detail_fs_levels[top - 1].retry = at;
                        detail_fs_levels[top - 1].next = at;
                    } else {
                        unsure = true;
                        if d == detail_FS_NOT_SAME {
                            detail_fs_fail(r, aukio::Err.Again, detail_fs_cur, failure);
                            stays = true;
                        }
                    }
                } else {
                    detail_fs_fail(r, detail_fs_err(d), detail_fs_cur, failure);
                    stays = true;
                }
            }
            detail_fs_path.resize(lv.name_off);
            if top > 0 && stays { detail_fs_levels[top - 1].keeps = true; }
            continue;
        }
        if charged >= limits.max_entries {
            capped = true;
            break;
        }
        detail_fs_levels[top].next = lv.next + 1;
        detail_fs_take(lv.next);
        let h = aukio_sys::fs_enter(lv.dir, detail_fs_cur, device);
        // Entering a folder is not charged; anything else done with this entry is.
        if h < 0 || top + 1 > limits.max_depth { charged += 1; }
        if h >= 0 {
            detail_fs_hook(1, lv.dir, device);
            if top + 1 > limits.max_depth {
                aukio_sys::fs_close(h);
                deep = true;
                detail_fs_levels[top].keeps = true;
            } else {
                detail_fs_push(h);
            }
            continue;
        }
        if h == detail_FS_GONE {
            vanished += 1;
            continue;
        }
        if h == detail_FS_NOT_FOLDER {
            let u = aukio_sys::fs_unlink(lv.dir, detail_fs_cur);
            if u == 0 {
                r.removed += 1;
            } else if u == detail_FS_IS_FOLDER {
                // It became a folder after it was opened: look at it again (charged again, so a swap back and forth
                // cannot keep the call going).
                detail_fs_levels[top].next = lv.next;
            } else if u == detail_FS_GONE {
                vanished += 1;
            } else {
                detail_fs_fail(r, detail_fs_err(u), detail_fs_cur, failure);
                detail_fs_levels[top].keeps = true;
            }
            continue;
        }
        if h == detail_FS_OTHER_DEVICE {
            detail_fs_fail(r, aukio::Err.Unsupported, detail_fs_cur, failure);
        } else {
            detail_fs_fail(r, detail_fs_err(h), detail_fs_cur, failure);
        }
        detail_fs_levels[top].keeps = true;
    }
    detail_fs_reset(parent);
    // `EntryLimit` only when the tree shrank, so "call again while EntryLimit" always ends; a call whose limit was
    // filled by entries it could not remove reports what it met instead, with `stopped` set.
    r.stopped = capped || unsure;
    if r.stopped && (r.removed > 0 || vanished > 0) {
        r.end = aukio::TreeEnd.EntryLimit;
    } else if deep {
        r.end = aukio::TreeEnd.DepthLimit;
    } else if r.failed > 0 {
        r.end = aukio::TreeEnd.Failed;
    } else if r.stopped {
        // The limit was filled by entries that kept turning into folders while the call removed them, or a folder
        // kept changing after it was listed.
        r.end = aukio::TreeEnd.Failed;
        r.err = aukio::Err.Again;
    }
    return r;
}
