//! Pure-Rust ADB transport message framing (`CNXN`, `AUTH`, `STLS`, `OPEN`, `OKAY`, `CLSE`, `WRTE`).

/// ADB protocol version (`0x01000001`).
pub const PROTOCOL_VERSION: u32 = 0x0100_0001;
/// Default max payload requested by the client (1 MiB, supported by modern Android).
pub const MAX_PAYLOAD: u32 = 1024 * 1024;
/// STLS protocol version for Android 11+ Wireless Debugging TLS upgrade.
pub const STLS_VERSION: u32 = 0x0100_0000;
/// Header length in bytes (`6 * u32` little-endian).
pub const HEADER_LEN: usize = 24;

pub mod cmd {
    pub const SYNC: u32 = 0x434E_5953; // "SYNC"
    pub const CNXN: u32 = 0x4E58_4E43; // "CNXN"
    pub const AUTH: u32 = 0x4854_5541; // "AUTH"
    pub const STLS: u32 = 0x534C_5453; // "STLS"
    pub const OPEN: u32 = 0x4E45_504F; // "OPEN"
    pub const OKAY: u32 = 0x5941_4B4F; // "OKAY"
    pub const CLSE: u32 = 0x4553_4C43; // "CLSE"
    pub const WRTE: u32 = 0x4554_5257; // "WRTE"
}

pub mod auth_type {
    pub const TOKEN: u32 = 1;
    pub const SIGNATURE: u32 = 2;
    pub const RSAPUBLICKEY: u32 = 3;
}

/// Errors encountered while decoding an ADB frame.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum WireError {
    #[error("frame header truncated")]
    TruncatedHeader,
    #[error("frame payload truncated (expected {expected}, got {actual})")]
    TruncatedPayload { expected: usize, actual: usize },
    #[error("frame magic mismatch (command {command:#x}, magic {magic:#x})")]
    BadMagic { command: u32, magic: u32 },
    #[error("frame checksum mismatch (expected {expected:#x}, got {actual:#x})")]
    BadChecksum { expected: u32, actual: u32 },
    #[error("frame payload exceeds limit ({len} > {limit})")]
    PayloadTooLarge { len: usize, limit: usize },
}

/// One ADB protocol packet.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AdbPacket {
    pub command: u32,
    pub arg0: u32,
    pub arg1: u32,
    pub payload: Vec<u8>,
}

/// Computes the ADB wire checksum (wrapping sum of payload bytes).
pub fn checksum(payload: &[u8]) -> u32 {
    payload.iter().fold(0u32, |acc, &b| acc.wrapping_add(u32::from(b)))
}

impl AdbPacket {
    pub fn new(command: u32, arg0: u32, arg1: u32, payload: Vec<u8>) -> Self {
        Self { command, arg0, arg1, payload }
    }

    pub fn cnxn(banner: &str) -> Self {
        Self::new(cmd::CNXN, PROTOCOL_VERSION, MAX_PAYLOAD, banner.as_bytes().to_vec())
    }

    pub fn stls() -> Self {
        Self::new(cmd::STLS, STLS_VERSION, 0, Vec::new())
    }

    pub fn open(local_id: u32, destination: &str) -> Self {
        let mut payload = destination.as_bytes().to_vec();
        payload.push(0);
        Self::new(cmd::OPEN, local_id, 0, payload)
    }

    pub fn okay(local_id: u32, remote_id: u32) -> Self {
        Self::new(cmd::OKAY, local_id, remote_id, Vec::new())
    }

    pub fn clse(local_id: u32, remote_id: u32) -> Self {
        Self::new(cmd::CLSE, local_id, remote_id, Vec::new())
    }

    pub fn wrte(local_id: u32, remote_id: u32, data: Vec<u8>) -> Self {
        Self::new(cmd::WRTE, local_id, remote_id, data)
    }

    /// Encodes header + payload to ADB little-endian wire bytes.
    pub fn encode(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(HEADER_LEN + self.payload.len());
        let len = u32::try_from(self.payload.len()).expect("ADB payload fits in u32");
        let sum = checksum(&self.payload);
        let magic = self.command ^ 0xFFFF_FFFF;

        for word in [self.command, self.arg0, self.arg1, len, sum, magic] {
            out.extend_from_slice(&word.to_le_bytes());
        }
        out.extend_from_slice(&self.payload);
        out
    }

    /// Decodes a single packet from a contiguous slice, validating magic and checksum.
    pub fn decode(bytes: &[u8]) -> Result<(Self, usize), WireError> {
        if bytes.len() < HEADER_LEN {
            return Err(WireError::TruncatedHeader);
        }
        let word = |idx: usize| -> u32 {
            let start = idx * 4;
            u32::from_le_bytes([bytes[start], bytes[start + 1], bytes[start + 2], bytes[start + 3]])
        };
        let command = word(0);
        let arg0 = word(1);
        let arg1 = word(2);
        let len = word(3) as usize;
        let expected_sum = word(4);
        let magic = word(5);

        if magic != (command ^ 0xFFFF_FFFF) {
            return Err(WireError::BadMagic { command, magic });
        }
        if len > MAX_PAYLOAD as usize {
            return Err(WireError::PayloadTooLarge { len, limit: MAX_PAYLOAD as usize });
        }
        let total = HEADER_LEN + len;
        if bytes.len() < total {
            return Err(WireError::TruncatedPayload { expected: len, actual: bytes.len() - HEADER_LEN });
        }
        let payload = bytes[HEADER_LEN..total].to_vec();
        let actual_sum = checksum(&payload);
        if actual_sum != expected_sum {
            return Err(WireError::BadChecksum { expected: expected_sum, actual: actual_sum });
        }
        Ok((Self { command, arg0, arg1, payload }, total))
    }
}
