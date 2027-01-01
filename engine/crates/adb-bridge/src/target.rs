//! Target parsing, validation, and transport priority selection for wireless-only ADB.
//!
//! Supported transports are LAN Wireless Debugging (`_adb-tls-connect._tcp`) and direct remote
//! Tailscale targets (IPv4 `100.64.0.0/10`, IPv6 `fd7a::/48` / `fd7a:115c:a1e0::/48`, or `MagicDNS`
//! hostnames). USB is intentionally excluded.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

/// Wireless transport type, ordered from highest to lowest priority.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum TransportKind {
    Lan = 0,
    Tailscale = 1,
}

/// Classification of a user-configured remote wireless debugging endpoint.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum TargetKind {
    Lan,
    TailscaleV4,
    TailscaleV6,
    MagicDns,
    PublicIp,
    Invalid,
}

/// A validated `host:port` wireless ADB target.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WirelessTarget {
    pub host: String,
    pub port: u16,
    pub kind: TargetKind,
}

impl WirelessTarget {
    /// Returns whether LAN mDNS discovery should be skipped for this target.
    ///
    /// Tailscale L3 tunnels and `MagicDNS` hostnames do not traverse multicast DNS.
    pub fn skips_mdns(&self) -> bool {
        matches!(self.kind, TargetKind::TailscaleV4 | TargetKind::TailscaleV6 | TargetKind::MagicDns)
    }

    /// Returns whether the UI should warn the user about a publicly routable target.
    pub fn warns_public_ip(&self) -> bool {
        self.kind == TargetKind::PublicIp
    }

    /// Maps the target to its transport priority bucket, when valid.
    pub fn transport_kind(&self) -> Option<TransportKind> {
        match self.kind {
            TargetKind::Lan => Some(TransportKind::Lan),
            TargetKind::TailscaleV4 | TargetKind::TailscaleV6 | TargetKind::MagicDns => Some(TransportKind::Tailscale),
            TargetKind::PublicIp => Some(TransportKind::Tailscale),
            TargetKind::Invalid => None,
        }
    }

    /// Formats the endpoint as `host:port` (or `[ipv6]:port`).
    pub fn formatted(&self) -> String {
        if self.host.contains(':') && !self.host.starts_with('[') {
            format!("[{}]:{}", self.host, self.port)
        } else {
            format!("{}:{}", self.host, self.port)
        }
    }
}

/// Returns whether `ip` belongs to Tailscale's CGNAT (`100.64.0.0/10`) or ULA prefixes.
pub fn is_tailscale_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            let o = v4.octets();
            o[0] == 100 && (o[1] & 0xC0) == 64
        }
        IpAddr::V6(v6) => {
            let s = v6.segments();
            s[0] == 0xFD7A && ((s[1] == 0 && s[2] == 0) || (s[1] == 0x115C && s[2] == 0xA1E0))
        }
    }
}

/// Returns whether `ip` is RFC 1918 private, link-local, or loopback (same-LAN/hotspot).
pub fn is_lan_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_lan_v4(v4),
        IpAddr::V6(v6) => is_lan_v6(v6),
    }
}

fn is_lan_v4(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    o[0] == 10
        || (o[0] == 172 && (o[1] & 0xF0) == 16)
        || (o[0] == 192 && o[1] == 168)
        || (o[0] == 169 && o[1] == 254)
        || o[0] == 127
}

fn is_lan_v6(ip: Ipv6Addr) -> bool {
    let s = ip.segments();
    ip.is_loopback() || (s[0] & 0xFFC0) == 0xFE80 || (s[0] & 0xFE00) == 0xFC00
}

/// Classifies a host string without port.
pub fn classify_host(host: &str) -> TargetKind {
    let trimmed = host.trim().trim_start_matches('[').trim_end_matches(']');
    if trimmed.is_empty() {
        return TargetKind::Invalid;
    }

    if let Ok(ip) = trimmed.parse::<IpAddr>() {
        if is_tailscale_ip(ip) {
            return match ip {
                IpAddr::V4(_) => TargetKind::TailscaleV4,
                IpAddr::V6(_) => TargetKind::TailscaleV6,
            };
        }
        if is_lan_ip(ip) {
            return TargetKind::Lan;
        }
        return TargetKind::PublicIp;
    }

    if is_valid_hostname(trimmed) {
        if trimmed.to_ascii_lowercase().ends_with(".local") {
            return TargetKind::Lan;
        }
        return TargetKind::MagicDns;
    }

    TargetKind::Invalid
}

fn is_valid_hostname(host: &str) -> bool {
    !host.contains(' ')
        && !host.starts_with('.')
        && !host.ends_with('.')
        && host.split('.').all(|label| {
            !label.is_empty()
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
}

/// Parses a `host:port` (or `[ipv6]:port`) wireless ADB target string.
pub fn parse_target(raw: &str) -> WirelessTarget {
    let trimmed = raw.trim();
    let Some((host, port_str)) = split_host_port(trimmed) else {
        return WirelessTarget { host: trimmed.to_string(), port: 0, kind: TargetKind::Invalid };
    };
    let Ok(port) = port_str.parse::<u16>() else {
        return WirelessTarget { host: host.to_string(), port: 0, kind: TargetKind::Invalid };
    };
    if port == 0 {
        return WirelessTarget { host: host.to_string(), port: 0, kind: TargetKind::Invalid };
    }
    let kind = classify_host(host);
    WirelessTarget { host: host.to_string(), port, kind }
}

fn split_host_port(input: &str) -> Option<(&str, &str)> {
    if let Some(rest) = input.strip_prefix('[') {
        let (host, port) = rest.split_once("]:")?;
        return Some((host, port));
    }
    let (host, port) = input.rsplit_once(':')?;
    if host.contains(':') {
        return None;
    }
    Some((host, port))
}

/// Selects the highest-priority valid wireless target (`Lan > Tailscale`).
pub fn select_best_endpoint<'a>(
    lan_endpoints: &'a [WirelessTarget],
    remote_target: Option<&'a WirelessTarget>,
) -> Option<(TransportKind, &'a WirelessTarget)> {
    if let Some(lan) = lan_endpoints.iter().find(|t| t.kind == TargetKind::Lan && t.port > 0) {
        return Some((TransportKind::Lan, lan));
    }
    let remote = remote_target?;
    let kind = remote.transport_kind()?;
    (remote.port > 0).then_some((kind, remote))
}
