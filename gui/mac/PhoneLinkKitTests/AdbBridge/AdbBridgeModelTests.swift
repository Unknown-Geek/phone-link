import Foundation
import PhoneLinkEngine
import Testing
@testable import PhoneLinkKit

private final class FakeAdbBridgeApi: AdbBridgeApiProtocol, @unchecked Sendable {
    var settingsValue = AdbBridgeSettings(
        enabled: false,
        remoteTarget: nil,
        largeFileThresholdMb: 100,
        scrcpyJarPath: nil
    )
    var lanEndpoints: [String] = []
    var connected = false

    func settings() -> AdbBridgeSettings { settingsValue }

    func setSettings(settings: AdbBridgeSettings) {
        settingsValue = settings
        if !settings.enabled {
            connected = false
            lanEndpoints = []
        }
    }

    func shouldRunMdns() -> Bool {
        guard settingsValue.enabled else { return false }
        guard let raw = settingsValue.remoteTarget, !raw.isEmpty else { return true }
        return !validateAdbTarget(raw: raw).skipsMdns
    }

    func setLanEndpoints(endpoints: [String]) {
        guard settingsValue.enabled else {
            lanEndpoints = []
            return
        }
        lanEndpoints = endpoints
    }

    func connectBest() async throws -> AdbBridgeState {
        guard settingsValue.enabled else { throw FeatureApiError.NotAvailable(reason: "disabled") }
        connected = !lanEndpoints.isEmpty || (settingsValue.remoteTarget?.isEmpty == false)
        return status()
    }

    func disconnect() async throws {
        connected = false
    }

    func status() -> AdbBridgeState {
        let validation = settingsValue.remoteTarget.map { validateAdbTarget(raw: $0) }
        let activeTransport: AdbTransportKind?
        if connected && settingsValue.enabled {
            activeTransport = lanEndpoints.isEmpty ? .tailscale : .lan
        } else {
            activeTransport = nil
        }
        return AdbBridgeState(
            enabled: settingsValue.enabled,
            connected: connected && settingsValue.enabled,
            activeTransport: activeTransport,
            activeEndpoint: lanEndpoints.first ?? settingsValue.remoteTarget,
            remoteTargetKind: validation?.kind,
            remoteWarnsPublicIp: validation?.warnsPublicIp ?? false,
            remoteSkipsMdns: validation?.skipsMdns ?? false
        )
    }
}

@MainActor
struct AdbBridgeModelTests {
    private static func freshDefaults() -> (UserDefaults, String) {
        let suite = "phonelink-adb-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    @Test func disabledByDefaultKeepsDiscoveryStoppedAndRoutesNothing() {
        let (defaults, suite) = Self.freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var starts = 0
        var stops = 0
        let model = AdbBridgeModel(
            api: FakeAdbBridgeApi(),
            defaults: defaults,
            startDiscovery: { starts += 1 },
            stopDiscovery: { stops += 1 }
        )
        #expect(!model.enabled)
        #expect(model.healthLabel == String(localized: "Disabled"))
        #expect(starts == 0)
        #expect(stops == 1)
        #expect(!model.shouldRouteTransfer(hasDirectory: true, largestFileBytes: 500_000_000))
    }

    @Test func magicDnsSkipsMdnsAndPublicIpWarns() {
        let (defaults, suite) = Self.freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var starts = 0
        var stops = 0
        let model = AdbBridgeModel(
            api: FakeAdbBridgeApi(),
            defaults: defaults,
            startDiscovery: { starts += 1 },
            stopDiscovery: { stops += 1 }
        )
        model.enabled = true
        #expect(starts == 1)

        model.remoteTarget = "pixel.tailnet.ts.net:41234"
        #expect(model.targetValidation?.kind == .magicDns)
        #expect(model.targetValidation?.skipsMdns == true)
        #expect(model.targetValidation?.warnsPublicIp == false)
        #expect(stops == 2)

        model.remoteTarget = "203.0.113.10:5555"
        #expect(model.targetValidation?.kind == .publicIp)
        #expect(model.targetValidation?.warnsPublicIp == true)
    }

    @Test func lanTakesPriorityOverTailscaleAndThresholdRoutesBulkTransfers() async {
        let (defaults, suite) = Self.freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AdbBridgeModel(api: FakeAdbBridgeApi(), defaults: defaults)
        model.enabled = true
        model.remoteTarget = "100.64.5.6:40000"
        await model.connect()
        #expect(model.healthLabel == String(localized: "Tailscale"))

        model.updateDiscoveredLanEndpoints(["192.168.1.40:39001"])
        #expect(model.healthLabel == String(localized: "Wireless LAN"))

        #expect(!model.shouldRouteTransfer(hasDirectory: false, largestFileBytes: 10 * 1024 * 1024))
        #expect(model.shouldRouteTransfer(hasDirectory: true, largestFileBytes: 1024))
        #expect(model.shouldRouteTransfer(hasDirectory: false, largestFileBytes: 150 * 1024 * 1024))
    }
}
