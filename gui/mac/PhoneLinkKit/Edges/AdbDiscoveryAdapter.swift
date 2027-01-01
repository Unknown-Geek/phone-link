import Foundation
import Network
import os

private let log = AppLog(category: "adb-bridge")

/// Discovers LAN Android Wireless Debugging endpoints (`_adb-tls-connect._tcp`) using macOS
/// Bonjour (`NWBrowser`). Starts only while the wireless ADB bridge is enabled and mDNS is not
/// skipped for a Tailscale/MagicDNS target; stops immediately when disabled (zero idle CPU).
public final class AdbDiscoveryAdapter: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<NWBrowser?>(initialState: nil)
    private let handlerLock = OSAllocatedUnfairLock<(@Sendable ([String]) -> Void)?>(initialState: nil)
    private let queue = DispatchQueue(label: "dev.nlog.PhoneLink.adb-discovery")

    public var onEndpointsChanged: (@Sendable ([String]) -> Void)? {
        get { handlerLock.withLock { $0 } }
        set { handlerLock.withLock { $0 = newValue } }
    }

    public init(onEndpointsChanged: (@Sendable ([String]) -> Void)? = nil) {
        self.handlerLock.withLock { $0 = onEndpointsChanged }
    }

    public var isRunning: Bool {
        lock.withLock { $0 != nil }
    }

    public func start() {
        let shouldStart = lock.withLock { current -> Bool in
            guard current == nil else { return false }
            let descriptor = NWBrowser.Descriptor.bonjour(type: "_adb-tls-connect._tcp", domain: nil)
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let browser = NWBrowser(for: descriptor, using: params)
            current = browser
            return true
        }
        guard shouldStart, let browser = lock.withLock({ $0 }) else { return }

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            let endpoints = Self.extractHostPorts(from: results)
            self.onEndpointsChanged?(endpoints)
        }
        browser.stateUpdateHandler = { state in
            if case let .failed(error) = state {
                log.notice("wireless ADB Bonjour browser failed: \(error: error)")
            }
        }
        browser.start(queue: queue)
    }

    public func stop() {
        let browser = lock.withLock { current -> NWBrowser? in
            let existing = current
            current = nil
            return existing
        }
        browser?.cancel()
        if browser != nil {
            onEndpointsChanged?([])
        }
    }

    private static func extractHostPorts(from results: Set<NWBrowser.Result>) -> [String] {
        var found: [String] = []
        for result in results {
            if case let .service(name, type, domain, _) = result.endpoint {
                let host = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !host.isEmpty {
                    log.debug("discovered wireless ADB service \(host, privacy: .public) (\(type, privacy: .public).\(domain, privacy: .public))")
                }
            } else if case let .hostPort(host, port) = result.endpoint {
                let hostText = "\(host)"
                let entry = hostText.contains(":") ? "[\(hostText)]:\(port.rawValue)" : "\(hostText):\(port.rawValue)"
                found.append(entry)
            }
        }
        return found.sorted()
    }
}
