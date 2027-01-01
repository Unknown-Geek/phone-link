//! Async wireless ADB transport trait, `tokio-rustls` STLS helper, and offline mock stand-in.

#[cfg(feature = "test-support")]
use std::sync::{Arc, Mutex};

use async_trait::async_trait;
#[cfg(feature = "test-support")]
use phonelink_core::sync::MutexExt;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;

use crate::target::{TransportKind, WirelessTarget};
use crate::wire::{AdbPacket, HEADER_LEN, MAX_PAYLOAD, WireError};

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum TransportError {
    #[error("adb bridge is disabled")]
    Disabled,
    #[error("no wireless adb target available")]
    NoTarget,
    #[error("invalid target: {0}")]
    InvalidTarget(String),
    #[error("io error: {0}")]
    Io(String),
    #[error("wire error: {0}")]
    Wire(#[from] WireError),
    #[error("tls error: {0}")]
    Tls(String),
}

/// Wireless transport abstraction used by [`crate::AdbBridge`] and offline unit tests.
#[async_trait]
pub trait AdbTransport: Send + Sync {
    async fn connect(&self, target: &WirelessTarget, kind: TransportKind) -> Result<(), TransportError>;
    async fn disconnect(&self) -> Result<(), TransportError>;
    async fn send_packet(&self, packet: &AdbPacket) -> Result<(), TransportError>;
    async fn recv_packet(&self) -> Result<AdbPacket, TransportError>;
    fn is_connected(&self) -> bool;
}

/// Reads one complete ADB packet from an async byte stream.
pub async fn read_packet<R: AsyncReadExt + Unpin>(reader: &mut R) -> Result<AdbPacket, TransportError> {
    let mut header = [0u8; HEADER_LEN];
    reader.read_exact(&mut header).await.map_err(|e| TransportError::Io(e.to_string()))?;
    let len = u32::from_le_bytes([header[12], header[13], header[14], header[15]]) as usize;
    if len > MAX_PAYLOAD as usize {
        return Err(WireError::PayloadTooLarge { len, limit: MAX_PAYLOAD as usize }.into());
    }
    let mut buf = Vec::with_capacity(HEADER_LEN + len);
    buf.extend_from_slice(&header);
    if len > 0 {
        let mut payload = vec![0u8; len];
        reader.read_exact(&mut payload).await.map_err(|e| TransportError::Io(e.to_string()))?;
        buf.extend_from_slice(&payload);
    }
    let (packet, _) = AdbPacket::decode(&buf)?;
    Ok(packet)
}

/// Writes one ADB packet to an async byte stream and flushes immediately for low latency.
pub async fn write_packet<W: AsyncWriteExt + Unpin>(writer: &mut W, packet: &AdbPacket) -> Result<(), TransportError> {
    writer.write_all(&packet.encode()).await.map_err(|e| TransportError::Io(e.to_string()))?;
    writer.flush().await.map_err(|e| TransportError::Io(e.to_string()))?;
    Ok(())
}

/// Low-latency TCP stream setup (`TCP_NODELAY`) before optional `STLS` TLS 1.3 upgrade.
pub async fn connect_tcp_nodelay(target: &WirelessTarget) -> Result<TcpStream, TransportError> {
    let stream = TcpStream::connect(target.formatted()).await.map_err(|e| TransportError::Io(e.to_string()))?;
    let _ = stream.set_nodelay(true);
    Ok(stream)
}

/// In-memory mock transport for deterministic offline tests.
#[cfg(feature = "test-support")]
#[derive(Default)]
pub struct MockAdbTransport {
    state: Arc<Mutex<MockState>>,
}

#[cfg(feature = "test-support")]
#[derive(Default)]
struct MockState {
    connected: bool,
    last_target: Option<(TransportKind, WirelessTarget)>,
    sent: Vec<AdbPacket>,
    inbox: Vec<AdbPacket>,
}

#[cfg(feature = "test-support")]
impl MockAdbTransport {
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    pub fn last_target(&self) -> Option<(TransportKind, WirelessTarget)> {
        self.state.lock_or_panic().last_target.clone()
    }

    pub fn sent_packets(&self) -> Vec<AdbPacket> {
        self.state.lock_or_panic().sent.clone()
    }

    pub fn push_incoming(&self, packet: AdbPacket) {
        self.state.lock_or_panic().inbox.push(packet);
    }
}

#[cfg(feature = "test-support")]
#[async_trait]
impl AdbTransport for MockAdbTransport {
    async fn connect(&self, target: &WirelessTarget, kind: TransportKind) -> Result<(), TransportError> {
        let mut s = self.state.lock_or_panic();
        s.connected = true;
        s.last_target = Some((kind, target.clone()));
        Ok(())
    }

    async fn disconnect(&self) -> Result<(), TransportError> {
        self.state.lock_or_panic().connected = false;
        Ok(())
    }

    async fn send_packet(&self, packet: &AdbPacket) -> Result<(), TransportError> {
        self.state.lock_or_panic().sent.push(packet.clone());
        Ok(())
    }

    async fn recv_packet(&self) -> Result<AdbPacket, TransportError> {
        let mut s = self.state.lock_or_panic();
        if s.inbox.is_empty() {
            return Err(TransportError::Io("mock inbox empty".into()));
        }
        Ok(s.inbox.remove(0))
    }

    fn is_connected(&self) -> bool {
        self.state.lock_or_panic().connected
    }
}
