//! Optional wireless-only ADB bridge API for the macOS app.
//!
//! Disabled by default; keeps all `UniFFI` types inside `engine/src/api/` so no extra binding
//! crate entries are required.

use std::sync::Arc;

use phonelink_adb_bridge::target::{TargetKind, TransportKind, parse_target};
use phonelink_adb_bridge::{AdbBridge, AdbBridgeConfig, AdbBridgeStatus};

use super::FeatureApiError;

/// Active wireless transport kind (`Lan > Tailscale`; USB is excluded).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AdbTransportKind {
    Lan,
    Tailscale,
}

impl From<TransportKind> for AdbTransportKind {
    fn from(kind: TransportKind) -> Self {
        match kind {
            TransportKind::Lan => Self::Lan,
            TransportKind::Tailscale => Self::Tailscale,
        }
    }
}

/// Classification of a user-configured wireless ADB remote target.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AdbTargetKind {
    Lan,
    TailscaleV4,
    TailscaleV6,
    MagicDns,
    PublicIp,
    Invalid,
}

impl From<TargetKind> for AdbTargetKind {
    fn from(kind: TargetKind) -> Self {
        match kind {
            TargetKind::Lan => Self::Lan,
            TargetKind::TailscaleV4 => Self::TailscaleV4,
            TargetKind::TailscaleV6 => Self::TailscaleV6,
            TargetKind::MagicDns => Self::MagicDns,
            TargetKind::PublicIp => Self::PublicIp,
            TargetKind::Invalid => Self::Invalid,
        }
    }
}

/// Result of validating a wireless ADB `host:port` target string.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AdbTargetValidation {
    pub host: String,
    pub port: u16,
    pub kind: AdbTargetKind,
    pub skips_mdns: bool,
    pub warns_public_ip: bool,
}

/// Settings for the optional wireless-only ADB bridge.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AdbBridgeSettings {
    pub enabled: bool,
    pub remote_target: Option<String>,
    pub large_file_threshold_mb: u32,
    pub scrcpy_jar_path: Option<String>,
}

impl From<AdbBridgeConfig> for AdbBridgeSettings {
    fn from(c: AdbBridgeConfig) -> Self {
        Self {
            enabled: c.enabled,
            remote_target: c.remote_target,
            large_file_threshold_mb: u32::try_from(c.large_file_threshold_bytes / (1024 * 1024)).unwrap_or(100),
            scrcpy_jar_path: c.scrcpy_jar_path,
        }
    }
}

impl From<AdbBridgeSettings> for AdbBridgeConfig {
    fn from(s: AdbBridgeSettings) -> Self {
        Self {
            enabled: s.enabled,
            remote_target: s.remote_target.filter(|t| !t.trim().is_empty()),
            large_file_threshold_bytes: u64::from(s.large_file_threshold_mb.max(1)) * 1024 * 1024,
            scrcpy_jar_path: s.scrcpy_jar_path.filter(|p| !p.trim().is_empty()),
        }
    }
}

/// Read-only status snapshot of the wireless ADB bridge.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AdbBridgeState {
    pub enabled: bool,
    pub connected: bool,
    pub active_transport: Option<AdbTransportKind>,
    pub active_endpoint: Option<String>,
    pub remote_target_kind: Option<AdbTargetKind>,
    pub remote_warns_public_ip: bool,
    pub remote_skips_mdns: bool,
}

impl From<AdbBridgeStatus> for AdbBridgeState {
    fn from(s: AdbBridgeStatus) -> Self {
        Self {
            enabled: s.enabled,
            connected: s.connected,
            active_transport: s.active_transport.map(Into::into),
            active_endpoint: s.active_endpoint,
            remote_target_kind: s.remote_target_kind.map(Into::into),
            remote_warns_public_ip: s.remote_warns_public_ip,
            remote_skips_mdns: s.remote_skips_mdns,
        }
    }
}

/// Validates a wireless ADB target string without initiating any network activity.
#[uniffi::export]
pub fn validate_adb_target(raw: String) -> AdbTargetValidation {
    let parsed = parse_target(&raw);
    AdbTargetValidation {
        skips_mdns: parsed.skips_mdns(),
        warns_public_ip: parsed.warns_public_ip(),
        host: parsed.host,
        port: parsed.port,
        kind: parsed.kind.into(),
    }
}

/// Returns whether a transfer should route via wireless `adb sync` instead of stock LTW.
#[uniffi::export]
pub fn should_route_transfer_via_adb(
    enabled: bool,
    connected: bool,
    has_directory: bool,
    largest_file_bytes: u64,
    threshold_mb: u32,
) -> bool {
    phonelink_adb_bridge::sync::should_route_via_adb(
        enabled,
        connected,
        has_directory,
        largest_file_bytes,
        u64::from(threshold_mb.max(1)) * 1024 * 1024,
    )
}

/// The wireless-only ADB bridge object exposed from `Engine::adb_bridge()`.
#[derive(uniffi::Object)]
pub struct AdbBridgeApi {
    bridge: Arc<AdbBridge>,
}

impl AdbBridgeApi {
    pub(crate) fn new(bridge: Arc<AdbBridge>) -> Arc<Self> {
        Arc::new(Self { bridge })
    }
}

#[uniffi::export]
impl AdbBridgeApi {
    pub fn settings(&self) -> AdbBridgeSettings {
        self.bridge.config().into()
    }

    pub fn set_settings(&self, settings: AdbBridgeSettings) {
        self.bridge.set_config(settings.into());
    }

    pub fn status(&self) -> AdbBridgeState {
        self.bridge.status().into()
    }

    pub fn should_run_mdns(&self) -> bool {
        self.bridge.should_run_mdns()
    }

    pub fn set_lan_endpoints(&self, endpoints: Vec<String>) {
        self.bridge.set_lan_endpoints(endpoints);
    }

    pub async fn connect_best(&self) -> Result<AdbBridgeState, FeatureApiError> {
        self.bridge
            .connect_best()
            .await
            .map(Into::into)
            .map_err(|e| FeatureApiError::NotAvailable { reason: e.to_string() })
    }

    pub async fn disconnect(&self) -> Result<(), FeatureApiError> {
        self.bridge.disconnect().await.map_err(|e| FeatureApiError::Internal { message: e.to_string() })
    }
}
