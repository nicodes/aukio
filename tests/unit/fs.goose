// The parts of the file-system primitives that need no file system: the Linux machine classifier (only x86_64 and
// aarch64 are known; anything else must make the calls report `Err.Unsupported` rather than guess flag values), the
// handling of locks that are not held, paths that cannot name a file, the judges of owners, access lists and sticky
// folders, and the reading of Windows reparse data.
import aukio from "../..";
import platform.aukio;

var failure: u8[64] = [0; 64];

fn main() {
    for m in ["x86_64", "aarch64", "riscv64", "loongarch64", "i686", "i386", "armv7l", "aarch64_be", "ppc64le",
              "s390x", "x86_64 ", "", "arm64"] {
        print("machine '", m, "': ", aukio::detail_linux_arch(m));
    }
    var none = aukio::FileLock {};
    aukio::unlock_file(none);
    print("unlock of no lock: ", none.handle, " ", none.id);
    var forged = aukio::FileLock { 0, 12345 };
    aukio::unlock_file(forged);
    print("unlock of a lock never taken: ", forged.handle, " ", forged.id);
    var forged2 = aukio::FileLock { 1, 1 };
    print("remove_locked_file without a lock: ", aukio::remove_locked_file(forged2, "x.lock"));
    print("empty path: ", aukio::path_kind("").err, " ", aukio::create_private_dir("").err, " ",
          aukio::try_lock_file("").err, " ", aukio::remove_tree("", aukio::TreeLimits {}, failure).err);
    print("bad limits: ", aukio::remove_tree("x", aukio::TreeLimits { 0, 64 }, failure).err, " ",
          aukio::remove_tree("x", aukio::TreeLimits { 10, 1025 }, failure).err);
    // macOS access lists in their text form: deny entries and the caller's own entries never widen anything; an
    // allow entry giving anyone else more than reading does, one passed on to children only included; a line out of
    // form is unknown.
    let header = "!#acl 1\n";
    let everyone_deny = "group:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny:delete\n";
    let own_allow = "user:FFFFEEEE-DDDD-CCCC-BBBB-AAAA000001F5:me:501:allow:read,write,delete\n";
    let read_allow = "group:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:staff:20:allow:read,list,search,readattr,readsecurity\n";
    let write_allow = "group:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:allow:write\n";
    let inherit_only = "group:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:allow,file_inherit,only_inherit:write\n";
    let other_user = "user:FFFFEEEE-DDDD-CCCC-BBBB-AAAA000001F6:you:502:allow:add_file\n";
    print("acl text: ", aukio::detail_acl_text(str(header, everyone_deny)[..], 501), " ",
          aukio::detail_acl_text(str(header, own_allow, read_allow)[..], 501), " ",
          aukio::detail_acl_text(str(header, everyone_deny, write_allow)[..], 501), " ",
          aukio::detail_acl_text(str(header, inherit_only)[..], 501), " ",
          aukio::detail_acl_text(str(header, other_user)[..], 501), " ",
          aukio::detail_acl_text(str(header, own_allow)[..], 502), " ",
          aukio::detail_acl_text(str(header, "user:x:allow:write\n")[..], 501), " ",
          aukio::detail_acl_text("", 501));
    // Windows access lists in binary form. The caller's SID S-1-5-21-1-2-3-1001 and another, S-1-5-21-1-2-3-1002.
    var me:  u8[>..] = [];
    var you: u8[>..] = [];
    for b in [1, 5, 0, 0, 0, 0, 0, 5, 21, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 233, 3, 0, 0] { me.push(b as! u8); }
    for b in [1, 5, 0, 0, 0, 0, 0, 5, 21, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 234, 3, 0, 0] { you.push(b as! u8); }
    var system: u8[>..] = [];
    for b in [1, 1, 0, 0, 0, 0, 0, 5, 18, 0, 0, 0] { system.push(b as! u8); }
    var creator: u8[>..] = [];
    for b in [1, 1, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0] { creator.push(b as! u8); }
    var everyone: u8[>..] = [];
    for b in [1, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0] { everyone.push(b as! u8); }
    // FILE_ALL_ACCESS for me and SYSTEM: private. Read for everyone: still private. Write for another user, or full
    // control for everyone: shared. The same as an inherit-only entry: shared too (new children would be); a denying
    // one: private. An entry of an unknown kind: unknown. A list cut short: unknown. An object entry that writes:
    // shared. A compound entry: unknown. Full control for CREATOR OWNER, inherit-only: private; for the folder itself,
    // where it means nothing: shared.
    print("acl bytes: ", aukio::detail_acl_bytes(acl_of(2, ace(0, 0, 2032127, me)[..], ace(0, 0, 2032127, system)[..])[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(2, ace(0, 0, 2032127, me)[..], ace(0, 0, 1179817, everyone)[..])[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(2, ace(0, 0, 2032127, me)[..], ace(0, 0, 2, you)[..])[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(1, ace(0, 0, 268435456, everyone)[..], "")[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(2, ace(0, 8, 2032127, everyone)[..], ace(1, 0, 2032127, you)[..])[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(1, ace(30, 0, 2, you)[..], "")[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(1, ace(0, 0, 2, you)[..], "")[..2 + 6], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(1, ace(5, 0, 65536, you)[..], "")[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(1, ace(4, 0, 2, you)[..], "")[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(1, ace(0, 11, 2032127, creator)[..], "")[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(1, ace(0, 0, 2032127, creator)[..], "")[..], me[..]));
    // Linux default access lists, for user 1000: the owner's own entries and read-only ones keep it private; others,
    // the owning group, a named user or group that may write make it shared, unless the mask takes the write away; a
    // named entry for the caller is the caller's; a list out of form is unknown.
    print("posix acl: ", aukio::detail_posix_acl(posix([1, 7, 0, 4, 0, 0, 32, 0, 0])[..], 1000), " ",
          aukio::detail_posix_acl(posix([1, 7, 0, 4, 5, 0, 32, 5, 0])[..], 1000), " ",
          aukio::detail_posix_acl(posix([1, 7, 0, 4, 7, 0, 32, 0, 0])[..], 1000), " ",
          aukio::detail_posix_acl(posix([1, 7, 0, 4, 0, 0, 32, 2, 0])[..], 1000), " ",
          aukio::detail_posix_acl(posix([1, 7, 0, 2, 7, 1001, 4, 0, 0, 16, 5, 0, 32, 0, 0])[..], 1000), " ",
          aukio::detail_posix_acl(posix([1, 7, 0, 2, 7, 1001, 4, 0, 0, 16, 7, 0, 32, 0, 0])[..], 1000), " ",
          aukio::detail_posix_acl(posix([1, 7, 0, 2, 7, 1000, 4, 0, 0, 16, 7, 0, 32, 0, 0])[..], 1000), " ",
          aukio::detail_posix_acl(posix([1, 7, 0, 8, 6, 50, 4, 0, 0, 16, 7, 0, 32, 0, 0])[..], 1000), " ",
          aukio::detail_posix_acl(posix([64, 7, 0])[..], 1000), " ",
          aukio::detail_posix_acl(posix([1, 7, 0])[..2 + 6], 1000), " ",
          aukio::detail_posix_acl("", 1000));
    // File systems with owners of their own: ext4, xfs, btrfs, tmpfs, f2fs, zfs, bcachefs; not overlayfs (its layers
    // may be anything), NFS, CIFS, SMB2, WSL's drvfs (9p), vfat, exfat, ntfs3, FUSE. On macOS apfs and hfs, unless mounted to ignore ownership.
    var local = "linux fs:";
    print(local, " ", aukio::detail_linux_fs_local(61267), " ", aukio::detail_linux_fs_local(1481003842), " ",
          aukio::detail_linux_fs_local(2435016766), " ", aukio::detail_linux_fs_local(16914836), " ",
          aukio::detail_linux_fs_local(4076150800), " ", aukio::detail_linux_fs_local(801189825), " ",
          aukio::detail_linux_fs_local(3393526350), " | ", aukio::detail_linux_fs_local(2035054128), " ",
          aukio::detail_linux_fs_local(26985), " ", aukio::detail_linux_fs_local(4283649346), " ",
          aukio::detail_linux_fs_local(4266872130), " ", aukio::detail_linux_fs_local(16914839), " ",
          aukio::detail_linux_fs_local(19780), " ", aukio::detail_linux_fs_local(538032816), " ",
          aukio::detail_linux_fs_local(1397118030), " ", aukio::detail_linux_fs_local(1702057286), " ",
          aukio::detail_linux_fs_local(0));
    print("mac fs: ", aukio::detail_mac_fs_local("apfs", 0), " ", aukio::detail_mac_fs_local("hfs", 4096), " ",
          aukio::detail_mac_fs_local("apfs", 2097152), " ", aukio::detail_mac_fs_local("msdos", 0), " ",
          aukio::detail_mac_fs_local("exfat", 0), " ", aukio::detail_mac_fs_local("smbfs", 0), " ",
          aukio::detail_mac_fs_local("nfs", 0), " ", aukio::detail_mac_fs_local("webdav", 0), " ",
          aukio::detail_mac_fs_local("afpfs", 0), " ", aukio::detail_mac_fs_local("macfuse", 0));
    // One rule for every path: trailing separators are dropped, a last component `.` or `..` is refused.
    for path in ["a/", "a//", "a/b/", "/", "//", "a", "a/.b", "...", "a/.", "a/./", "a/..", ".", "..", "./", "../"] {
        form(path);
    }
    // Owners the system has: the same verdict of the same test, as the system's; anything else unknown.
    print("system: ", aukio::detail_system(0), " ", aukio::detail_system(1), " ", aukio::detail_system(2), " ",
          aukio::detail_system(3), " ", aukio::detail_system(4));
    // Backend answers: kind times 16, the ownership code, 8 for sticky. Sticky only on a folder of the caller's or the
    // system's; a link and an ownership code not known are unknown.
    for r in [32, 36, 44, 45, 41, 33, 42, 43, 29, 52, 60, 22, 38, 39, 47, 0] { owner(r); }
    var admins: u8[>..] = [];
    for b in [1, 2, 0, 0, 0, 0, 0, 5, 32, 0, 0, 0, 32, 2, 0, 0] { admins.push(b as! u8); }
    var installer: u8[>..] = [];
    for b in [1, 6, 0, 0, 0, 0, 0, 5, 80, 0, 0, 0, 181, 137, 251, 56, 25, 132, 194, 203, 92, 108, 35, 109, 87, 0, 119,
              110, 192, 2, 100, 135] { installer.push(b as! u8); }
    var users: u8[>..] = [];
    for b in [1, 2, 0, 0, 0, 0, 0, 5, 32, 0, 0, 0, 33, 2, 0, 0] { users.push(b as! u8); }
    var authenticated: u8[>..] = [];
    for b in [1, 1, 0, 0, 0, 0, 0, 5, 11, 0, 0, 0] { authenticated.push(b as! u8); }
    print("system sids: ", aukio::detail_sid_system(system[..]), " ", aukio::detail_sid_system(admins[..]), " ",
          aukio::detail_sid_system(installer[..]), " ", aukio::detail_sid_system(users[..]), " ",
          aukio::detail_sid_system(me[..]), " ", aukio::detail_sid_system(creator[..]));
    // TrustedInstaller with full control: private. Then sticky lists, each with the system's full control first:
    // `C:\`'s (Users read and execute, Authenticated Users add a subfolder, and modify for new children only): shared
    // and sticky. Add a file and attributes for others: sticky. Others with FILE_DELETE_CHILD, DELETE, WRITE_DAC,
    // WRITE_OWNER, GENERIC_WRITE, GENERIC_ALL, MAXIMUM_ALLOWED or ACCESS_SYSTEM_SECURITY: not sticky. FILE_DELETE_CHILD
    // for new children only, or for the caller: sticky. An object or compound entry, an unknown kind, a list cut
    // short: not sticky. A denying entry: skipped.
    print("acl bytes system: ", aukio::detail_acl_bytes(acl_of(1, ace(0, 0, 2032127, installer)[..], "")[..], me[..]),
          " ", aukio::detail_acl_bytes(acl_of(2, ace(0, 3, 2032127, system)[..], ace(0, 0, 4, authenticated)[..])[..],
              me[..]));
    print("sticky: ", sticky(ace(0, 3, 1179817, users)[..], ace(0, 11, 1245631, authenticated)[..], ace(0, 0, 4, authenticated)[..], me[..]),
          " ", sticky(ace(0, 0, 2 | 4 | 16 | 256 | 1048576, users)[..], "", "", me[..]),
          " ", sticky(ace(0, 0, 4 | 64, users)[..], "", "", me[..]),
          " ", sticky(ace(0, 0, 65536, users)[..], "", "", me[..]),
          " ", sticky(ace(0, 0, 262144, users)[..], "", "", me[..]),
          " ", sticky(ace(0, 0, 524288, users)[..], "", "", me[..]),
          " ", sticky(ace(0, 0, 1073741824, users)[..], "", "", me[..]),
          " ", sticky(ace(0, 0, 268435456, users)[..], "", "", me[..]),
          " ", sticky(ace(0, 0, 33554432, users)[..], "", "", me[..]),
          " ", sticky(ace(0, 0, 16777216, users)[..], "", "", me[..]),
          " | ", sticky(ace(0, 11, 64, users)[..], "", "", me[..]),
          " ", sticky(ace(0, 0, 2032127, me)[..], "", "", me[..]),
          " ", sticky(ace(1, 0, 2032127, users)[..], "", "", me[..]),
          " | ", sticky(ace(5, 0, 4, users)[..], "", "", me[..]),
          " ", sticky(ace(4, 0, 4, users)[..], "", "", me[..]),
          " ", sticky(ace(30, 0, 4, users)[..], "", "", me[..]),
          " ", aukio::detail_acl_sticky(acl_of(1, ace(0, 0, 4, users)[..], "")[..2 + 6], me[..]),
          " ", aukio::detail_acl_sticky("", me[..]));
    // Windows reparse data: a symbolic link to `\??\C:\dir`, a relative one, a junction, a share, a volume, a name in
    // another form, another tag, text that is not UTF-16, data cut short, an empty name; then text beyond ASCII (é and
    // a character beyond the first plane).
    reparse(2684354572, 0, wide("\\??\\C:\\dir")[..]);
    reparse(2684354572, 1, wide("..\\x\\y")[..]);
    reparse(2684354563, 0, wide("\\??\\D:\\target")[..]);
    reparse(2684354563, 0, wide("\\??\\C:")[..]);
    reparse(2684354572, 0, wide("\\??\\UNC\\server\\share")[..]);
    reparse(2684354563, 0, wide("\\??\\Volume{1234}\\")[..]);
    reparse(2684354572, 0, wide("\\Device\\HarddiskVolume1\\x")[..]);
    reparse(2684354563, 1, wide("relative")[..]);
    reparse(2147483675, 0, wide("\\??\\C:\\app.exe")[..]);
    reparse(2684354589, 0, wide("target")[..]);
    reparse(2684354572, 1, [97, 55357]);
    reparse(2684354572, 1, [56832, 97]);
    reparse(2684354572, 1, []);
    reparse(2684354572, 1, [233, 55357, 56832]);
    var cut = make_reparse(2684354572, 1, wide("abc")[..]);
    var cut_out: u8[>..] = [];
    print("reparse cut: ", aukio::detail_reparse_target(cut[..cut.len - 2], cut_out), " ",
          aukio::detail_reparse_target(cut[..12], cut_out), " '", cut_out[..], "'");
    // Linux uid maps: the initial namespace's, root mapped to root with a short count, a rootless container's (0 to a
    // subordinate uid), one without 0, padded columns, and out of form.
    print("uid map root: ", aukio::detail_uid_map_root("         0          0 4294967295\n"), " ",
          aukio::detail_uid_map_root("0 0 1\n1000 1000 1\n"), " ",
          aukio::detail_uid_map_root("         0     100001          1\n      1000       1000          1\n"), " ",
          aukio::detail_uid_map_root("1000 1000 1\n"), " ", aukio::detail_uid_map_root("0 0 0\n"), " ",
          aukio::detail_uid_map_root("0 0\n"), " ", aukio::detail_uid_map_root("0 x 1\n"), " ",
          aukio::detail_uid_map_root(""), " ", aukio::detail_uid_map_root("0 0 99999999999\n"));
    // Windows roots, opened with their trailing backslash; anything with a name below a root is not one.
    for path in ["\\", "/", "C:\\", "c:/", "C:", "C:\\x", "\\\\server\\share", "\\\\server\\share\\", "//server/share",
                 "\\\\server", "\\\\server\\share\\x", "\\\\?\\C:\\", "\\\\?\\C:", "\\\\.\\C:\\",
                 "\\\\?\\UNC\\server\\share\\", "\\\\?\\UNC\\server", "\\\\?\\Volume{1234-5678}\\",
                 "\\\\?\\Volume{1234-5678}", "\\\\?\\Volume{1234-5678}\\x", "\\\\?\\GLOBALROOT\\Device",
                 "\\\\?\\GLOBALROOT\\Device\\HarddiskVolumeShadowCopy3\\", "\\\\?\\GLOBALROOT\\Device\\HarddiskVolume3",
                 "\\\\?\\GLOBALROOT\\Device\\HarddiskVolume3\\x", "\\\\.\\PhysicalDrive0",
                 "\\\\server\\\\share", ""] {
        print("windows root '", path, "': ", aukio::detail_win_root(path));
    }
    // `C:` resolved by GetFullPathNameW (here given, in UTF-16, as `long_dir` ends it): with the drive's current
    // folder at its root it is `\\?\C:\` and keeps its separator; elsewhere it is a folder below and drops it.
    for full in ["\\\\?\\C:\\", "\\\\?\\C:\\work\\", "\\\\?\\UNC\\server\\share\\", "\\\\?\\Volume{\xc3\xa9}\\"] {
        var wide: u8[>..] = [];
        for c in full {
            wide.push(c);
            wide.push(0);
        }
        print("windows resolved root '", full, "': ", aukio::detail_win_root_wide(wide[..]));
    }
    var link_out: u8[>..] = [];
    print("read_link of no path: ", aukio::read_link("", link_out), " ", aukio::read_link("a/.", link_out), " ",
          aukio::read_link("a/..", link_out), " ", link_out.len);
    var f = aukio::Folder { 0, 999 };
    var names:  u8[>..]  = [];
    var bounds: i64[>..] = [];
    print("read of a folder never opened: ", aukio::read_folder(f, names, bounds).err, " ", aukio::open_folder("").err,
          " ", aukio::path_owner("").err);
    aukio::close_folder(f);
    print("close of a folder never opened: ", f.handle, " ", f.id);
}

// One access-list entry: its kind, flags, mask and SID, with the size in its header.
fn ace(kind: u8, flags: u8, mask: u32, sid: const u8[:]) -> u8[>..] {
    var e: u8[>..] = [];
    let size = 8 + sid.len;
    e.push(kind);
    e.push(flags);
    e.push((size & 255) as! u8);
    e.push((size >> 8) as! u8);
    for i in 4 { e.push(((mask >> (8 * i)) & 255) as! u8); }
    e.append(sid);
    return e;
}

// Prints what `aukio::detail_fs_form` makes of `path`.
fn form(path: const u8[:]) {
    var formed: u8[>..] = [];
    let ok = aukio::detail_fs_form(path, formed);
    print("form '", path, "': ", ok, " '", formed[..], "'");
}

// A Linux access list in its extended-attribute form: version 2, then (tag, permissions, id) triples.
fn posix(entries: const i64[:]) -> u8[>..] {
    var l: u8[>..] = [];
    l.push(2);
    for i in 3 { l.push(0); }
    var k = 0;
    while k + 2 < entries.len {
        l.push(entries[k] as! u8);
        l.push(0);
        l.push(entries[k + 1] as! u8);
        l.push(0);
        for i in 4 { l.push(((entries[k + 2] >> (8 * i)) & 255) as! u8); }
        k += 3;
    }
    return l;
}

// An access list of `n` entries, `a` then `b`, with its header.
fn acl_of(n: i64, a: const u8[:], b: const u8[:]) -> u8[>..] {
    var l: u8[>..] = [];
    let size = 8 + a.len + b.len;
    l.push(2);
    l.push(0);
    l.push((size & 255) as! u8);
    l.push((size >> 8) as! u8);
    l.push(n as! u8);
    l.push(0);
    l.push(0);
    l.push(0);
    l.append(a);
    l.append(b);
    return l;
}

// Prints the `OwnerInfo` for backend answer `r`.
fn owner(r: i64) {
    let o = aukio::detail_owner_info(r);
    print("owner ", r, ": ", o.kind, " ", o.owner, " ", o.sticky);
}

// Whether the access list of SYSTEM's full control (for this folder and children) followed by `a`, `b` and `c` (each
// an entry or empty) is sticky for `mine`.
fn sticky(a: const u8[:], b: const u8[:], c: const u8[:], mine: const u8[:]) -> bool {
    var system: u8[>..] = [];
    for x in [1, 1, 0, 0, 0, 0, 0, 5, 18, 0, 0, 0] { system.push(x as! u8); }
    var l: u8[>..] = [];
    let first = ace(0, 3, 2032127, system[..]);
    let n = 1 + (if a.len > 0 { 1 } else { 0 }) + (if b.len > 0 { 1 } else { 0 }) + (if c.len > 0 { 1 } else { 0 });
    let size = 8 + first.len + a.len + b.len + c.len;
    l.push(2);
    l.push(0);
    l.push((size & 255) as! u8);
    l.push((size >> 8) as! u8);
    l.push(n as! u8);
    for i in 3 { l.push(0); }
    l.append(first[..]);
    l.append(a);
    l.append(b);
    l.append(c);
    return aukio::detail_acl_sticky(l[..], mine);
}

// The UTF-16 code units of ASCII `text`.
fn wide(text: const u8[:]) -> i64[>..] {
    var u: i64[>..] = [];
    for b in text { u.push(b); }
    return u;
}

// Reparse data of tag `tag` whose substitute name is `units` (an empty print name after it), with a symbolic link's
// flags `flags`.
fn make_reparse(tag: u32, flags: i64, units: const i64[:]) -> u8[>..] {
    let link = tag == 2684354572;
    var names: u8[>..] = [];
    for c in units {
        names.push((c & 255) as! u8);
        names.push((c >> 8) as! u8);
    }
    var d: u8[>..] = [];
    for i in 4 { d.push(((tag >> (8 * i)) & 255) as! u8); }
    let length = (if link { 12 } else { 8 }) + names.len;
    d.push((length & 255) as! u8);
    d.push((length >> 8) as! u8);
    d.push(0);
    d.push(0);
    for v in [0, names.len, names.len, 0] {
        d.push((v & 255) as! u8);
        d.push((v >> 8) as! u8);
    }
    if link { for i in 4 { d.push(((flags >> (8 * i)) & 255) as! u8); } }
    d.append(names[..]);
    return d;
}

// Prints what `aukio::detail_reparse_target` makes of reparse data built by `make_reparse`.
fn reparse(tag: u32, flags: i64, units: const i64[:]) {
    let d = make_reparse(tag, flags, units);
    var out: u8[>..] = [];
    let r = aukio::detail_reparse_target(d[..], out);
    var ascii = true;
    for b in out { if b > 127 { ascii = false; } }
    if ascii {
        print("reparse ", tag, " ", flags, ": ", r, " '", out[..], "'");
    } else {
        // Bytes beyond ASCII as numbers, so the output stays ASCII on every console.
        var bytes: u8[>..] = [];
        for b in out { bytes.append(str(b, " ")); }
        print("reparse ", tag, " ", flags, ": ", r, " bytes ", bytes[..]);
    }
}
