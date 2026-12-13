// The parts of the file-system primitives that need no file system: the Linux machine classifier (only x86_64 and
// aarch64 are known; anything else must make the calls report `Err.Unsupported` rather than guess flag values), the
// handling of locks that are not held, and paths that cannot name a file.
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
