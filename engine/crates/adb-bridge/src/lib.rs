//! Optional wireless-only ADB bridge (LAN Wireless Debugging and Tailscale direct).
//!
//! Disabled by default; performs zero network or discovery activity until explicitly enabled.

pub mod scrcpy;
pub mod sync;
pub mod target;
pub mod transport;
pub mod wire;

use std::sync::{Arc, Mutex};

use phonelink_core::sync::MutexExt;
use tracing::info;

use crate::target::{TargetKind, TransportKind, WirelessTarget, parse_target, select_best_endpoint};
use crate::transport::{AdbTransport, TransportError};

/// Configuration for the optional wireless-only ADB bridge.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AdbBridgeConfig {
    pub enabled: bool,
    /// Optional user-supplied remote target (`100.64.x.x:port`, `[fd7a::1]:port`, or `phone.ts.net:port`).
    pub remote_target: Option<String>,
    /// File size threshold in bytes above which single files route to `adb sync` (default 100 MiB).
    pub large_file_threshold_bytes: u64,
    /// User-supplied path to a `scrcpy`-compatible server JAR (no binary is bundled).
    pub scrcpy_jar_path: Option<String>,
}

impl Default for AdbBridgeConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            remote_target: None,
            large_file_threshold_bytes: sync::DEFAULT_LARGE_FILE_THRESHOLD_BYTES,
            scrcpy_jar_path: None,
        }
    }
}

/// Snapshot of the wireless ADB bridge state.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AdbBridgeStatus {
    pub enabled: bool,
    pub connected: bool,
    pub active_transport: Option<TransportKind>,
    pub active_endpoint: Option<String>,
    pub remote_target_kind: Option<TargetKind>,
    pub remote_warns_public_ip: bool,
    pub remote_skips_mdns: bool,
}

#[derive(Default)]
struct State {
    config: AdbBridgeConfig,
    lan_endpoints: Vec<WirelessTarget>,
    active_transport: Option<TransportKind>,
    active_endpoint: Option<String>,
}

/// Coordinates wireless-only ADB target validation, priority selection, and transport lifecycle.
pub struct AdbBridge {
    state: Mutex<State>,
    transport: Option<Arc<dyn AdbTransport>>,
}

impl Default for AdbBridge {
    fn default() -> Self {
        Self::new()
    }
}

impl AdbBridge {
    pub fn new() -> Self {
        Self { state: Mutex::new(State::default()), transport: None }
    }

    pub fn with_transport(transport: Arc<dyn AdbTransport>) -> Self {
        Self { state: Mutex::new(State::default()), transport: Some(transport) }
    }

    pub fn config(&self) -> AdbBridgeConfig {
        self.state.lock_or_panic().config.clone()
    }

    pub fn set_config(&self, config: AdbBridgeConfig) {
        let mut s = self.state.lock_or_panic();
        let disabled = !config.enabled;
        s.config = config;
        if disabled {
            s.active_transport = None;
            s.active_endpoint = None;
            s.lan_endpoints.clear();
        }
    }

    /// Updates LAN endpoints discovered by macOS Bonjour (`NWBrowser` for `_adb-tls-connect._tcp`).
    pub fn set_lan_endpoints(&self, raw_endpoints: Vec<String>) {
        let mut s = self.state.lock_or_panic();
        if !s.config.enabled {
            s.lan_endpoints.clear();
            return;
        }
        s.lan_endpoints =
            raw_endpoints.into_iter().map(|raw| parse_target(&raw)).filter(|t| t.kind == TargetKind::Lan).collect();
    }

    /// Returns whether LAN mDNS discovery should run right now.
    ///
    /// Always `false` when disabled; skipped when the configured target is Tailscale or `MagicDNS`.
    pub fn should_run_mdns(&self) -> bool {
        let s = self.state.lock_or_panic();
        if !s.config.enabled {
            return false;
        }
        match s.config.remote_target.as_deref() {
            Some(raw) if !raw.trim().is_empty() => !parse_target(raw).skips_mdns(),
            _ => true,
        }
    }

    /// Returns the best endpoint according to priority `Lan > Tailscale` (when enabled).
    pub fn best_endpoint(&self) -> Option<(TransportKind, WirelessTarget)> {
        let s = self.state.lock_or_panic();
        if !s.config.enabled {
            return None;
        }
        let remote = s.config.remote_target.as_deref().filter(|r| !r.trim().is_empty()).map(parse_target);
        select_best_endpoint(&s.lan_endpoints, remote.as_ref()).map(|(k, t)| (k, t.clone()))
    }

    /// Connects the configured transport to the highest-priority wireless target.
    pub async fn connect_best(&self) -> Result<AdbBridgeStatus, TransportError> {
        let (enabled, chosen) = {
            let s = self.state.lock_or_panic();
            let remote = s.config.remote_target.as_deref().filter(|r| !r.trim().is_empty()).map(parse_target);
            let chosen = if s.config.enabled {
                select_best_endpoint(&s.lan_endpoints, remote.as_ref()).map(|(k, t)| (k, t.clone()))
            } else {
                None
            };
            (s.config.enabled, chosen)
        };
        if !enabled {
            return Err(TransportError::Disabled);
        }
        let Some((kind, target)) = chosen else {
            return Err(TransportError::NoTarget);
        };
        if target.kind == TargetKind::Invalid {
            return Err(TransportError::InvalidTarget(target.host));
        }

        if let Some(transport) = &self.transport {
            transport.connect(&target, kind).await?;
            let mut s = self.state.lock_or_panic();
            s.active_transport = Some(kind);
            s.active_endpoint = Some(target.formatted());
            info!(transport = ?kind, skips_mdns = target.skips_mdns(), "wireless ADB bridge connected");
            return Ok(self.status_locked(&s));
        }

        // Direct live TCP/TLS handshake requires a user-supplied pre-paired key; record selected target cleanly.
        let mut s = self.state.lock_or_panic();
        s.active_transport = Some(kind);
        s.active_endpoint = Some(target.formatted());
        Ok(self.status_locked(&s))
    }

    pub async fn disconnect(&self) -> Result<(), TransportError> {
        if let Some(transport) = &self.transport {
            transport.disconnect().await?;
        }
        let mut s = self.state.lock_or_panic();
        s.active_transport = None;
        s.active_endpoint = None;
        Ok(())
    }

    pub fn status(&self) -> AdbBridgeStatus {
        let s = self.state.lock_or_panic();
        self.status_locked(&s)
    }

    fn status_locked(&self, s: &State) -> AdbBridgeStatus {
        let remote = s.config.remote_target.as_deref().filter(|r| !r.trim().is_empty()).map(parse_target);
        let connected = s.config.enabled
            && s.active_transport.is_some()
            && self.transport.as_ref().is_none_or(|t| t.is_connected());
        AdbBridgeStatus {
            enabled: s.config.enabled,
            connected,
            active_transport: if connected { s.active_transport } else { None },
            active_endpoint: if connected { s.active_endpoint.clone() } else { None },
            remote_target_kind: remote.as_ref().map(|t| t.kind),
            remote_warns_public_ip: remote.as_ref().is_some_and(WirelessTarget::warns_public_ip),
            remote_skips_mdns: remote.as_ref().is_some_and(WirelessTarget::skips_mdns),
        }
    }
}

#[cfg(test)]
mod tests;
