namespace aukio_sys;

// The macOS backend. In this skeleton it only proves that the generated platform file binds the operating
// system's own library; the kqueue reactor arrives with the first real backend work.
extern "aukio_libc" {
    fn getpid() -> i32;
}

// The operating system this backend is for.
fn os() -> const u8[:] { return "macos"; }

// The process id, read through the operating system library.
fn process_id() -> i64 { return getpid(); }
