namespace aukio_sys;

// The Windows backend. In this skeleton it only proves that the generated platform file binds the operating
// system's own library; the WSAPoll reactor arrives with the first real backend work.
extern "kernel32" {
    fn GetCurrentProcessId() -> u32;
}

// The operating system this backend is for.
fn os() -> const u8[:] { return "windows"; }

// The process id, read through the operating system library.
fn process_id() -> i64 { return GetCurrentProcessId(); }
