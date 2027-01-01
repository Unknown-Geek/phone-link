import Foundation
import Observation
import PhoneLinkEngine

/// Mirroring transport mode when the optional wireless ADB bridge is enabled.
public enum AdbMirrorMode: String, CaseIterable, Identifiable, Sendable {
    case native
    case adb

    public var id: String { rawValue }
}

/// Resolution cap for wireless ADB mirroring mode.
public enum AdbMirrorResolution: String, CaseIterable, Identifiable, Sendable {
    case p1080 = "1080p"
    case p720 = "720p"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .p1080: String(localized: "1080p")
        case .p720: String(localized: "720p (Smoother on Weak Wi-Fi)")
        }
    }
}

/// Manages the optional wireless-only ADB bridge (LAN Wireless Debugging and Tailscale direct).
/// Disabled by default; keeps all stock Link to Windows behavior intact while turned off.
@MainActor
@Observable
public final class AdbBridgeModel {
    public private(set) var state: AdbBridgeState
    public private(set) var targetValidation: AdbTargetValidation?
    public private(set) var lastError: String?

    public var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: PreferenceKeys.adbBridgeEnabled)
            syncToEngine()
        }
    }

    public var remoteTarget: String {
        didSet {
            defaults.set(remoteTarget, forKey: PreferenceKeys.adbRemoteTarget)
            syncToEngine()
        }
    }

    public var largeFileThresholdMB: Int {
        didSet {
            let clamped = max(10, min(2048, largeFileThresholdMB))
            if largeFileThresholdMB != clamped {
                largeFileThresholdMB = clamped
                return
            }
            defaults.set(clamped, forKey: PreferenceKeys.adbLargeFileThresholdMB)
            syncToEngine()
        }
    }

    public var mirrorMode: AdbMirrorMode {
        didSet { defaults.set(mirrorMode.rawValue, forKey: PreferenceKeys.adbMirrorMode) }
    }

    public var scrcpyJarPath: String {
        didSet {
            defaults.set(scrcpyJarPath, forKey: PreferenceKeys.adbScrcpyJarPath)
            syncToEngine()
        }
    }

    public var mirrorResolution: AdbMirrorResolution {
        didSet { defaults.set(mirrorResolution.rawValue, forKey: PreferenceKeys.adbMirrorResolution) }
    }

    public var mirrorBitrateMbps: Int {
        didSet {
            let clamped = max(4, min(24, mirrorBitrateMbps))
            if mirrorBitrateMbps != clamped {
                mirrorBitrateMbps = clamped
                return
            }
            defaults.set(clamped, forKey: PreferenceKeys.adbMirrorBitrateMbps)
        }
    }

    public var turnScreenOff: Bool {
        didSet { defaults.set(turnScreenOff, forKey: PreferenceKeys.adbMirrorTurnScreenOff) }
    }

    public var stayAwake: Bool {
        didSet { defaults.set(stayAwake, forKey: PreferenceKeys.adbMirrorStayAwake) }
    }

    private let api: any AdbBridgeApiProtocol
    private let defaults: UserDefaults
    private let startDiscovery: () -> Void
    private let stopDiscovery: () -> Void

    public init(
        api: any AdbBridgeApiProtocol,
        defaults: UserDefaults = .standard,
        startDiscovery: @escaping () -> Void = {},
        stopDiscovery: @escaping () -> Void = {}
    ) {
        self.api = api
        self.defaults = defaults
        self.startDiscovery = startDiscovery
        self.stopDiscovery = stopDiscovery

        self.enabled = defaults.bool(forKey: PreferenceKeys.adbBridgeEnabled)
        self.remoteTarget = defaults.string(forKey: PreferenceKeys.adbRemoteTarget) ?? ""
        let storedThreshold = defaults.integer(forKey: PreferenceKeys.adbLargeFileThresholdMB)
        self.largeFileThresholdMB = storedThreshold > 0 ? max(10, min(2048, storedThreshold)) : 100
        self.mirrorMode = AdbMirrorMode(rawValue: defaults.string(forKey: PreferenceKeys.adbMirrorMode) ?? "") ?? .native
        self.scrcpyJarPath = defaults.string(forKey: PreferenceKeys.adbScrcpyJarPath) ?? ""
        self.mirrorResolution = AdbMirrorResolution(rawValue: defaults.string(forKey: PreferenceKeys.adbMirrorResolution) ?? "") ?? .p1080
        let storedBitrate = defaults.integer(forKey: PreferenceKeys.adbMirrorBitrateMbps)
        self.mirrorBitrateMbps = storedBitrate > 0 ? max(4, min(24, storedBitrate)) : 12
        self.turnScreenOff = defaults.bool(forKey: PreferenceKeys.adbMirrorTurnScreenOff)
        self.stayAwake = defaults.object(forKey: PreferenceKeys.adbMirrorStayAwake) as? Bool ?? true
        self.state = api.status()

        syncToEngine()
    }

    /// Status line for `ConnectionHealthPopover`.
    public var healthLabel: String {
        guard state.enabled else { return String(localized: "Disabled") }
        guard state.connected, let transport = state.activeTransport else {
            return String(localized: "Disconnected")
        }
        switch transport {
        case .lan: return String(localized: "Wireless LAN")
        case .tailscale: return String(localized: "Tailscale")
        }
    }

    public var isJarConfigured: Bool {
        let trimmed = scrcpyJarPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && FileManager.default.fileExists(atPath: trimmed)
    }

    /// Returns whether a transfer should route via wireless `adb sync` instead of stock LTW.
    public func shouldRouteTransfer(hasDirectory: Bool, largestFileBytes: UInt64) -> Bool {
        shouldRouteTransferViaAdb(
            enabled: state.enabled,
            connected: state.connected,
            hasDirectory: hasDirectory,
            largestFileBytes: largestFileBytes,
            thresholdMb: UInt32(largeFileThresholdMB)
        )
    }

    public func updateDiscoveredLanEndpoints(_ endpoints: [String]) {
        api.setLanEndpoints(endpoints: endpoints)
        state = api.status()
    }

    public func connect() async {
        lastError = nil
        do {
            state = try await api.connectBest()
        } catch {
            lastError = UserText.describe(error)
            state = api.status()
        }
    }

    public func disconnect() async {
        lastError = nil
        do {
            try await api.disconnect()
        } catch {
            lastError = UserText.describe(error)
        }
        state = api.status()
    }

    private func syncToEngine() {
        let trimmedTarget = remoteTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedJar = scrcpyJarPath.trimmingCharacters(in: .whitespacesAndNewlines)
        targetValidation = trimmedTarget.isEmpty ? nil : validateAdbTarget(raw: trimmedTarget)

        api.setSettings(settings: AdbBridgeSettings(
            enabled: enabled,
            remoteTarget: trimmedTarget.isEmpty ? nil : trimmedTarget,
            largeFileThresholdMb: UInt32(largeFileThresholdMB),
            scrcpyJarPath: trimmedJar.isEmpty ? nil : trimmedJar
        ))
        state = api.status()

        if api.shouldRunMdns() {
            startDiscovery()
        } else {
            stopDiscovery()
        }
    }
}
