import Foundation
import PhoneLinkEngine
import Testing
import WebKit
@testable import PhoneLinkKit

struct WebMessagingSettingsTests {
    @Test func providerStoreIdentifiersAreDeterministicAndDistinct() {
        let google = WebMessagingTab.googleMessages.dataStoreIdentifier
        let whatsapp = WebMessagingTab.whatsapp.dataStoreIdentifier
        #expect(google == WebMessagingSettings.googleMessagesStoreID)
        #expect(whatsapp == WebMessagingSettings.whatsappStoreID)
        #expect(google != nil)
        #expect(whatsapp != nil)
        #expect(google != whatsapp)
        #expect(WebMessagingTab.sms.dataStoreIdentifier == nil)
    }

    @MainActor
    @Test func providerDataStoresAreIsolatedFromDefaultAndSignInStores() throws {
        let googleStore = try #require(WebMessagingSettings.makeWebsiteDataStore(for: .googleMessages))
        let whatsappStore = try #require(WebMessagingSettings.makeWebsiteDataStore(for: .whatsapp))
        let signInStore = WKWebsiteDataStore.nonPersistent()
        let defaultStore = WKWebsiteDataStore.default()

        #expect(googleStore.identifier == WebMessagingSettings.googleMessagesStoreID)
        #expect(whatsappStore.identifier == WebMessagingSettings.whatsappStoreID)
        #expect(googleStore.identifier != whatsappStore.identifier)
        #expect(googleStore.isPersistent)
        #expect(whatsappStore.isPersistent)
        #expect(!signInStore.isPersistent)
        #expect(googleStore !== defaultStore)
        #expect(whatsappStore !== defaultStore)
        #expect(googleStore !== signInStore)
        #expect(whatsappStore !== signInStore)
        #expect(WebMessagingSettings.makeWebsiteDataStore(for: .sms) == nil)
    }

    @Test func enabledTabsAndEffectiveTabFallbackToSms() {
        #expect(WebMessagingSettings.enabledTabs(googleMessages: false, whatsapp: false) == [.sms])
        #expect(WebMessagingSettings.enabledTabs(googleMessages: true, whatsapp: false) == [.sms, .googleMessages])
        #expect(WebMessagingSettings.enabledTabs(googleMessages: false, whatsapp: true) == [.sms, .whatsapp])
        #expect(WebMessagingSettings.enabledTabs(googleMessages: true, whatsapp: true) == [.sms, .googleMessages, .whatsapp])

        #expect(WebMessagingSettings.effectiveTab(selected: .whatsapp, googleMessages: true, whatsapp: false) == .sms)
        #expect(WebMessagingSettings.effectiveTab(selected: .googleMessages, googleMessages: true, whatsapp: false) == .googleMessages)
        #expect(WebMessagingSettings.effectiveTab(selected: .whatsapp, googleMessages: false, whatsapp: true) == .whatsapp)
    }

    @Test func navigationAllowlistKeepsProviderHostsAndRejectsExternalLinks() {
        #expect(WebMessagingTab.googleMessages.allowsInAppNavigation(host: "messages.google.com"))
        #expect(WebMessagingTab.googleMessages.allowsInAppNavigation(host: "accounts.google.com"))
        #expect(!WebMessagingTab.googleMessages.allowsInAppNavigation(host: "example.com"))

        #expect(WebMessagingTab.whatsapp.allowsInAppNavigation(host: "web.whatsapp.com"))
        #expect(WebMessagingTab.whatsapp.allowsInAppNavigation(host: "media.whatsapp.net"))
        #expect(!WebMessagingTab.whatsapp.allowsInAppNavigation(host: "example.com"))

        #expect(!WebMessagingTab.sms.allowsInAppNavigation(host: "messages.google.com"))
    }
}
