import Dispatch
import Network
import os
import PhoneLinkEngine

/// Snapshot of the network path properties used to detect switches (including hotspot/interface
/// changes when SSID is unavailable without Location Services).
public struct NetworkPathSignature: Equatable, Sendable {
    public let satisfied: Bool
    public let interfaces: [String]
    public let isExpensive: Bool
    public let isConstrained: Bool

    public init(satisfied: Bool, interfaces: [String], isExpensive: Bool = false, isConstrained: Bool = false) {
        self.satisfied = satisfied
        self.interfaces = interfaces
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }
}

/// Internet reachability and the kind of the current path, from one `NWPathMonitor` that runs for
/// the adapter's lifetime. The engine's reachability flag and the PC status for the phone read the
/// same instance.
public final class NetworkPathMonitor: Reachability {
    private let monitor = NWPathMonitor()
    /// The latest path the monitor delivered; `nil` until the first one, which follows the start
    /// within milliseconds.
    private let path = OSAllocatedUnfairLock<NWPath?>(initialState: nil)
    private let lastSignature = OSAllocatedUnfairLock<NetworkPathSignature?>(initialState: nil)
    private let callback = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    /// Called off the main thread whenever the path becomes satisfied with a different signature
    /// than the previous update (new interface set, hotspot/expensive flag, or recovery from offline).
    public var onPathChanged: (@Sendable () -> Void)? {
        get { callback.withLock { $0 } }
        set { callback.withLock { $0 = newValue } }
    }

    public init() {
        let path = self.path
        let lastSignature = self.lastSignature
        let callback = self.callback
        monitor.pathUpdateHandler = { update in
            path.withLock { $0 = update }
            let current = NetworkPathSignature(
                satisfied: update.status == .satisfied,
                interfaces: update.availableInterfaces.map(\.name).sorted(),
                isExpensive: update.isExpensive,
                isConstrained: update.isConstrained
            )
            let changed = lastSignature.withLock { previous in
                let trigger = Self.shouldTriggerReconnect(previous: previous, current: current)
                previous = current
                return trigger
            }
            if changed {
                callback.withLock { $0 }?()
            }
        }
        monitor.start(queue: DispatchQueue(label: "\(PhoneLinkIdentity.bundleID).network-path"))
    }

    deinit {
        monitor.cancel()
    }

    public func isInternetAvailable() -> Bool {
        internetPath() != .unavailable
    }

    /// The kind of the current path; unavailable until the monitor delivered one.
    public func internetPath() -> PcInternetPath {
        guard let current = path.withLock({ $0 }) else { return .unavailable }
        return Self.kind(satisfied: current.status == .satisfied, uses: current.usesInterfaceType)
    }

    static func shouldTriggerReconnect(previous: NetworkPathSignature?, current: NetworkPathSignature) -> Bool {
        guard let previous else { return false }
        guard current.satisfied else { return false }
        return previous != current
    }

    /// A satisfied path's kind is the first of Wi-Fi, cellular and wired Ethernet it uses, else
    /// other; any other status is unavailable.
    static func kind(satisfied: Bool, uses: (NWInterface.InterfaceType) -> Bool) -> PcInternetPath {
        guard satisfied else { return .unavailable }
        if uses(.wifi) { return .wiFi }
        if uses(.cellular) { return .cellular }
        if uses(.wiredEthernet) { return .wiredEthernet }
        return .other
    }
}
