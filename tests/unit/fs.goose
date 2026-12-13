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
    // allow entry giving anyone else more than reading does; a line out of form is unknown.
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
    var everyone: u8[>..] = [];
    for b in [1, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0] { everyone.push(b as! u8); }
    // FILE_ALL_ACCESS for me and SYSTEM: private. Read for everyone: still private. Write for another user, or full
    // control for everyone: shared. The same as an inherit-only entry, or a denying one: private. An entry of an
    // unknown kind: unknown. A list cut short: unknown.
    print("acl bytes: ", aukio::detail_acl_bytes(acl_of(2, ace(0, 0, 2032127, me)[..], ace(0, 0, 2032127, system)[..])[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(2, ace(0, 0, 2032127, me)[..], ace(0, 0, 1179817, everyone)[..])[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(2, ace(0, 0, 2032127, me)[..], ace(0, 0, 2, you)[..])[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(1, ace(0, 0, 268435456, everyone)[..], "")[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(2, ace(0, 8, 2032127, everyone)[..], ace(1, 0, 2032127, you)[..])[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(1, ace(30, 0, 2, you)[..], "")[..], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(1, ace(0, 0, 2, you)[..], "")[..2 + 6], me[..]), " ",
          aukio::detail_acl_bytes(acl_of(1, ace(5, 0, 65536, you)[..], "")[..], me[..]));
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
