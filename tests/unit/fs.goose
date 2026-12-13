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
}
