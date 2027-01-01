import Foundation
import WebKit

/// Tabs shown at the top of the Messages section when optional web messaging providers are enabled.
public enum WebMessagingTab: String, CaseIterable, Identifiable, Sendable {
    case sms
    case googleMessages
    case whatsapp

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sms: String(localized: "SMS / RCS")
        case .googleMessages: String(localized: "Google Messages")
        case .whatsapp: String(localized: "WhatsApp")
        }
    }

    public var url: URL? {
        switch self {
        case .sms: nil
        case .googleMessages: URL(string: "https://messages.google.com/web")
        case .whatsapp: URL(string: "https://web.whatsapp.com")
        }
    }

    /// Deterministic fixed UUID identifying this provider's isolated `WKWebsiteDataStore`.
    /// Never `.default()` and never `.nonPersistent()` (used by Microsoft MSA sign-in).
    public var dataStoreIdentifier: UUID? {
        switch self {
        case .sms: nil
        case .googleMessages: WebMessagingSettings.googleMessagesStoreID
        case .whatsapp: WebMessagingSettings.whatsappStoreID
        }
    }

    /// Hosts allowed to navigate inside the embedded WebView; other links open in the default browser.
    public func allowsInAppNavigation(host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        switch self {
        case .sms:
            return false
        case .googleMessages:
            return host == "messages.google.com"
                || host == "accounts.google.com"
                || host.hasSuffix(".google.com")
                || host.hasSuffix(".gstatic.com")
                || host.hasSuffix(".googleusercontent.com")
        case .whatsapp:
            return host == "web.whatsapp.com"
                || host == "whatsapp.com"
                || host.hasSuffix(".whatsapp.com")
                || host.hasSuffix(".whatsapp.net")
        }
    }
}

/// Pure settings and `WKWebsiteDataStore` isolation helpers for optional web messaging tabs.
public enum WebMessagingSettings {
    /// Fixed deterministic identifier for Google Messages for Web.
    public static let googleMessagesStoreID = UUID(uuid: (
        0x9E, 0x4B, 0x6C, 0x2A, 0x3D, 0x71, 0x4F, 0x8B,
        0xA1, 0xE5, 0x2C, 0x8D, 0x4F, 0x6A, 0x90, 0x01
    ))

    /// Fixed deterministic identifier for WhatsApp Web.
    public static let whatsappStoreID = UUID(uuid: (
        0x9E, 0x4B, 0x6C, 0x2A, 0x3D, 0x71, 0x4F, 0x8B,
        0xA1, 0xE5, 0x2C, 0x8D, 0x4F, 0x6A, 0x90, 0x02
    ))

    /// Modern macOS Safari User-Agent so web messaging providers accept the embedded WebView.
    public static let safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15"

    /// Tabs currently enabled in order; `.sms` is always first.
    public static func enabledTabs(googleMessages: Bool, whatsapp: Bool) -> [WebMessagingTab] {
        var tabs: [WebMessagingTab] = [.sms]
        if googleMessages { tabs.append(.googleMessages) }
        if whatsapp { tabs.append(.whatsapp) }
        return tabs
    }

    /// Falls back to `.sms` when `selected` is disabled.
    public static func effectiveTab(selected: WebMessagingTab, googleMessages: Bool, whatsapp: Bool) -> WebMessagingTab {
        let enabled = enabledTabs(googleMessages: googleMessages, whatsapp: whatsapp)
        return enabled.contains(selected) ? selected : .sms
    }

    /// Returns a dedicated persistent `WKWebsiteDataStore(forIdentifier:)` for a web tab.
    @MainActor
    public static func makeWebsiteDataStore(for tab: WebMessagingTab) -> WKWebsiteDataStore? {
        guard let identifier = tab.dataStoreIdentifier else { return nil }
        return WKWebsiteDataStore(forIdentifier: identifier)
    }

    /// Deletes all persisted site data for a single web messaging provider's isolated store.
    @MainActor
    public static func clearDataStore(for tab: WebMessagingTab) async {
        guard let store = makeWebsiteDataStore(for: tab) else { return }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}
