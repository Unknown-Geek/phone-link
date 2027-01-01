use super::*;
use crate::scrcpy::{
    MirrorResolution, ScrcpyOptions, TouchEvent, encode_key_event, encode_touch_event, parse_video_packet_header,
};
use crate::sync::{
    DEFAULT_LARGE_FILE_THRESHOLD_BYTES, encode_data_chunk, encode_done, encode_send_header, remote_destination_path,
    should_route_via_adb,
};
use crate::transport::MockAdbTransport;
use crate::wire::{AdbPacket, WireError, cmd};

#[test]
fn disabled_by_default_matches_stock_ltw() {
    let bridge = AdbBridge::new();
    let status = bridge.status();
    assert!(!status.enabled);
    assert!(!status.connected);
    assert_eq!(status.active_transport, None);
    assert!(!bridge.should_run_mdns());
    assert!(bridge.best_endpoint().is_none());
    assert!(!should_route_via_adb(false, true, true, 500_000_000, DEFAULT_LARGE_FILE_THRESHOLD_BYTES));
}

#[test]
fn target_classification_distinguishes_lan_tailscale_magicdns_and_public_ip() {
    let lan = parse_target("192.168.1.42:5555");
    assert_eq!(lan.kind, TargetKind::Lan);
    assert!(!lan.skips_mdns());
    assert!(!lan.warns_public_ip());

    let ts4 = parse_target("100.88.12.5:38921");
    assert_eq!(ts4.kind, TargetKind::TailscaleV4);
    assert!(ts4.skips_mdns());
    assert!(!ts4.warns_public_ip());

    let ts6 = parse_target("[fd7a:115c:a1e0::ab12]:38921");
    assert_eq!(ts6.kind, TargetKind::TailscaleV6);
    assert!(ts6.skips_mdns());
    assert!(!ts6.warns_public_ip());

    let magic = parse_target("pixel-9.tail1234.ts.net:41234");
    assert_eq!(magic.kind, TargetKind::MagicDns);
    assert!(magic.skips_mdns());
    assert!(!magic.warns_public_ip());

    let public = parse_target("203.0.113.9:5555");
    assert_eq!(public.kind, TargetKind::PublicIp);
    assert!(public.warns_public_ip());
}

#[test]
fn priority_selects_lan_over_tailscale_and_magicdns_skips_mdns() {
    let bridge = AdbBridge::with_transport(MockAdbTransport::new());
    bridge.set_config(AdbBridgeConfig {
        enabled: true,
        remote_target: Some("pixel.tailnet.ts.net:41234".into()),
        ..Default::default()
    });
    assert!(!bridge.should_run_mdns(), "MagicDNS skips mDNS");

    // Without LAN endpoints, Tailscale/MagicDNS is picked.
    let (kind, target) = bridge.best_endpoint().expect("remote endpoint");
    assert_eq!(kind, TransportKind::Tailscale);
    assert_eq!(target.host, "pixel.tailnet.ts.net");

    // Adding a discovered LAN endpoint wins over Tailscale.
    bridge.set_lan_endpoints(vec!["192.168.1.50:39001".into()]);
    let (kind, target) = bridge.best_endpoint().expect("lan endpoint");
    assert_eq!(kind, TransportKind::Lan);
    assert_eq!(target.host, "192.168.1.50");
}

#[tokio::test]
async fn mock_connect_and_disconnect_lifecycle() {
    let mock = MockAdbTransport::new();
    let bridge = AdbBridge::with_transport(mock.clone());
    assert_eq!(bridge.connect_best().await.unwrap_err(), TransportError::Disabled);

    bridge.set_config(AdbBridgeConfig {
        enabled: true,
        remote_target: Some("100.64.10.2:40000".into()),
        ..Default::default()
    });
    let status = bridge.connect_best().await.expect("connect");
    assert!(status.connected);
    assert_eq!(status.active_transport, Some(TransportKind::Tailscale));
    assert!(status.remote_skips_mdns);
    assert_eq!(mock.last_target().unwrap().0, TransportKind::Tailscale);

    bridge.disconnect().await.expect("disconnect");
    assert!(!bridge.status().connected);
}

#[test]
fn wire_packet_round_trips_and_rejects_corruption() {
    let packet = AdbPacket::open(7, "sync:");
    let mut encoded = packet.encode();
    let (decoded, used) = AdbPacket::decode(&encoded).expect("decode");
    assert_eq!(used, encoded.len());
    assert_eq!(decoded, packet);
    assert_eq!(decoded.command, cmd::OPEN);

    let last = encoded.len() - 1;
    encoded[last] ^= 0x01;
    assert!(matches!(AdbPacket::decode(&encoded), Err(WireError::BadChecksum { .. })));
}

#[test]
fn sync_routing_and_framing_rules() {
    assert!(!should_route_via_adb(true, false, true, 500_000_000, DEFAULT_LARGE_FILE_THRESHOLD_BYTES));
    assert!(!should_route_via_adb(true, true, false, 1024, DEFAULT_LARGE_FILE_THRESHOLD_BYTES));
    assert!(should_route_via_adb(true, true, true, 1024, DEFAULT_LARGE_FILE_THRESHOLD_BYTES));
    assert!(should_route_via_adb(
        true,
        true,
        false,
        DEFAULT_LARGE_FILE_THRESHOLD_BYTES + 1,
        DEFAULT_LARGE_FILE_THRESHOLD_BYTES
    ));

    assert_eq!(remote_destination_path("../../secret/movie.mp4"), "/sdcard/Download/PhoneLink/secret/movie.mp4");
    assert!(encode_send_header("/sdcard/Download/PhoneLink/a.bin", 0o100644).starts_with(b"SEND"));
    assert!(encode_data_chunk(b"hello").starts_with(b"DATA"));
    assert!(encode_done(42).starts_with(b"DONE"));
}

#[test]
fn scrcpy_options_and_packet_headers() {
    let opts = ScrcpyOptions {
        resolution: MirrorResolution::FullHd1080p,
        turn_screen_off: true,
        stay_awake: true,
        ..Default::default()
    };
    let cmd = opts.server_command("3.1", "/data/local/tmp/scrcpy-server.jar");
    assert!(cmd.contains("video_codec=h264"));
    assert!(cmd.contains("max_fps=60"));
    assert!(cmd.contains("max_size=1920"));
    assert!(cmd.contains("turn_screen_off=true"));
    assert!(cmd.contains("stay_awake=true"));

    let mut header = [0u8; 12];
    header[0..8].copy_from_slice(&((1u64 << 62) | 12345).to_be_bytes());
    header[8..12].copy_from_slice(&4096u32.to_be_bytes());
    let parsed = parse_video_packet_header(header);
    assert!(!parsed.is_config);
    assert!(parsed.is_key_frame);
    assert_eq!(parsed.pts_us, 12345);
    assert_eq!(parsed.packet_size, 4096);

    assert_eq!(
        encode_touch_event(TouchEvent {
            action: 0,
            pointer_id: 1,
            x: 10,
            y: 20,
            screen_w: 1080,
            screen_h: 1920,
            pressure: 0xFFFF,
            buttons: 1,
        })[0],
        2
    );
    assert_eq!(encode_key_event(0, 4, 0, 0)[0], 0);
}
