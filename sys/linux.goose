namespace aukio_sys;

// The Linux backend. In this skeleton it only proves that the generated platform file binds the operating
// system's own library; the epoll reactor arrives with the first real backend work.
extern "aukio_libc" {
    fn getpid() -> i32;
}

// The operating system this backend is for.
fn os() -> const u8[:] { return "linux"; }

// The process id, read through the operating system library.
fn process_id() -> i64 { return getpid(); }
