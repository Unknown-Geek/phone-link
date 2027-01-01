//! Pure-Rust `adb sync` protocol framing and routing rules for large files and nested folders.

/// Default destination folder on Android for bulk transfers routed over wireless ADB.
pub const DEFAULT_REMOTE_DIR: &str = "/sdcard/Download/PhoneLink";
/// Maximum bytes per `DATA` chunk in `adb sync` (64 KiB).
pub const MAX_SYNC_CHUNK: usize = 64 * 1024;
/// Default threshold above which single files route over wireless ADB instead of stock LTW (100 MiB).
pub const DEFAULT_LARGE_FILE_THRESHOLD_BYTES: u64 = 100 * 1024 * 1024;

/// Decides whether a transfer should route over wireless ADB (`adb sync`) instead of stock LTW.
///
/// Small single files stay on stock LTW so transfers keep working when unplugged or off Wi-Fi/Tailscale.
pub fn should_route_via_adb(
    enabled: bool,
    connected: bool,
    has_directory: bool,
    largest_file_bytes: u64,
    threshold_bytes: u64,
) -> bool {
    enabled && connected && (has_directory || largest_file_bytes > threshold_bytes)
}

/// Sanitizes a relative file name into a destination path under [`DEFAULT_REMOTE_DIR`].
pub fn remote_destination_path(relative_name: &str) -> String {
    let cleaned: Vec<&str> =
        relative_name.split(['/', '\\']).filter(|part| !part.is_empty() && *part != "." && *part != "..").collect();
    if cleaned.is_empty() {
        return format!("{DEFAULT_REMOTE_DIR}/transfer.bin");
    }
    format!("{DEFAULT_REMOTE_DIR}/{}", cleaned.join("/"))
}

/// Encodes an `adb sync` `SEND` header (`b"SEND"`, path+mode length LE, `"<path>,<mode>"`).
pub fn encode_send_header(remote_path: &str, mode: u32) -> Vec<u8> {
    let spec = format!("{remote_path},{mode}");
    let len = u32::try_from(spec.len()).expect("sync path fits in u32");
    let mut out = Vec::with_capacity(8 + spec.len());
    out.extend_from_slice(b"SEND");
    out.extend_from_slice(&len.to_le_bytes());
    out.extend_from_slice(spec.as_bytes());
    out
}

/// Encodes an `adb sync` `DATA` chunk (`b"DATA"`, chunk length LE, chunk bytes).
pub fn encode_data_chunk(chunk: &[u8]) -> Vec<u8> {
    let slice = &chunk[..chunk.len().min(MAX_SYNC_CHUNK)];
    let len = u32::try_from(slice.len()).expect("sync chunk fits in u32");
    let mut out = Vec::with_capacity(8 + slice.len());
    out.extend_from_slice(b"DATA");
    out.extend_from_slice(&len.to_le_bytes());
    out.extend_from_slice(slice);
    out
}

/// Encodes an `adb sync` `DONE` trailer (`b"DONE"`, mtime seconds LE).
pub fn encode_done(mtime_secs: u32) -> Vec<u8> {
    let mut out = Vec::with_capacity(8);
    out.extend_from_slice(b"DONE");
    out.extend_from_slice(&mtime_secs.to_le_bytes());
    out
}
