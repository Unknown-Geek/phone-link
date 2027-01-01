//! `scrcpy`-compatible wireless H.264 server options, video packet headers, and input encoding.
//!
//! Feeds raw Annex-B H.264 frames directly into the existing macOS `MirrorVideoLayer` /
//! `H264Decoder` pipeline and accepts input from the existing `MirrorInputView`.

/// Remote mirroring resolution cap when ADB mode is active.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MirrorResolution {
    FullHd1080p,
    Hd720p,
}

impl MirrorResolution {
    pub fn max_size(self) -> u32 {
        match self {
            Self::FullHd1080p => 1920,
            Self::Hd720p => 1280,
        }
    }
}

/// Options used to launch a user-supplied `scrcpy`-compatible server JAR over wireless ADB.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScrcpyOptions {
    pub scid: u32,
    pub max_fps: u32,
    pub bit_rate_bps: u32,
    pub resolution: MirrorResolution,
    pub turn_screen_off: bool,
    pub stay_awake: bool,
    pub audio_enabled: bool,
}

impl Default for ScrcpyOptions {
    fn default() -> Self {
        Self {
            scid: 0x0001_2345,
            max_fps: 60,
            bit_rate_bps: 12_000_000,
            resolution: MirrorResolution::FullHd1080p,
            turn_screen_off: false,
            stay_awake: true,
            audio_enabled: false,
        }
    }
}

impl ScrcpyOptions {
    /// Builds the `app_process` command line launching `com.genymobile.scrcpy.Server` with H.264.
    pub fn server_command(&self, version: &str, remote_jar_path: &str) -> String {
        let mut args = vec![
            format!("CLASSPATH={remote_jar_path}"),
            "app_process".to_string(),
            "/".to_string(),
            "com.genymobile.scrcpy.Server".to_string(),
            version.to_string(),
            format!("scid={:08x}", self.scid),
            "tunnel_forward=true".to_string(),
            "video_codec=h264".to_string(),
            format!("max_fps={}", self.max_fps.clamp(15, 60)),
            format!("max_size={}", self.resolution.max_size()),
            format!("video_bit_rate={}", self.bit_rate_bps.clamp(1_000_000, 32_000_000)),
            format!("audio={}", self.audio_enabled),
            "control=true".to_string(),
            "send_frame_meta=true".to_string(),
        ];
        if self.turn_screen_off {
            args.push("turn_screen_off=true".to_string());
        }
        if self.stay_awake {
            args.push("stay_awake=true".to_string());
        }
        args.join(" ")
    }
}

/// Header preceding each encoded video frame in `scrcpy` v2/v3 metadata mode (12 bytes BE).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VideoPacketHeader {
    pub is_config: bool,
    pub is_key_frame: bool,
    pub pts_us: u64,
    pub packet_size: usize,
}

const FLAG_CONFIG: u64 = 1 << 63;
const FLAG_KEY_FRAME: u64 = 1 << 62;
const PTS_MASK: u64 = !(FLAG_CONFIG | FLAG_KEY_FRAME);

/// Parses a 12-byte big-endian `scrcpy` video packet header.
pub fn parse_video_packet_header(header: [u8; 12]) -> VideoPacketHeader {
    let raw_pts =
        u64::from_be_bytes([header[0], header[1], header[2], header[3], header[4], header[5], header[6], header[7]]);
    let packet_size = u32::from_be_bytes([header[8], header[9], header[10], header[11]]) as usize;
    VideoPacketHeader {
        is_config: raw_pts & FLAG_CONFIG != 0,
        is_key_frame: raw_pts & FLAG_KEY_FRAME != 0,
        pts_us: raw_pts & PTS_MASK,
        packet_size,
    }
}

/// Parameters for a `scrcpy` touch control message (type 2).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TouchEvent {
    pub action: u8,
    pub pointer_id: u64,
    pub x: i32,
    pub y: i32,
    pub screen_w: u16,
    pub screen_h: u16,
    pub pressure: u16,
    pub buttons: u32,
}

/// Encodes a `scrcpy` touch control message (type 2, 32 bytes BE).
pub fn encode_touch_event(event: TouchEvent) -> [u8; 32] {
    let mut out = [0u8; 32];
    out[0] = 2; // INJECT_TOUCH_EVENT
    out[1] = event.action;
    out[2..10].copy_from_slice(&event.pointer_id.to_be_bytes());
    out[10..14].copy_from_slice(&event.x.to_be_bytes());
    out[14..18].copy_from_slice(&event.y.to_be_bytes());
    out[18..20].copy_from_slice(&event.screen_w.to_be_bytes());
    out[20..22].copy_from_slice(&event.screen_h.to_be_bytes());
    out[22..24].copy_from_slice(&event.pressure.to_be_bytes());
    out[24..28].copy_from_slice(&event.buttons.to_be_bytes());
    out[28..32].copy_from_slice(&event.buttons.to_be_bytes());
    out
}

/// Encodes a `scrcpy` keycode control message (type 0, 14 bytes BE).
pub fn encode_key_event(action: u8, keycode: u32, repeat: u32, metastate: u32) -> [u8; 14] {
    let mut out = [0u8; 14];
    out[0] = 0; // INJECT_KEYCODE
    out[1] = action;
    out[2..6].copy_from_slice(&keycode.to_be_bytes());
    out[6..10].copy_from_slice(&repeat.to_be_bytes());
    out[10..14].copy_from_slice(&metastate.to_be_bytes());
    out
}
