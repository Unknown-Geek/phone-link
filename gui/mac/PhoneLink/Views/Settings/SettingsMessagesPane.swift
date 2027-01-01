import PhoneLinkKit
import SwiftUI

/// Messages: whether the phone's messages show on this Mac, and the phone's contacts that name them
/// (call history is in the Calls pane).
struct SettingsMessagesPane: View {
    @Environment(SettingsModel.self) private var model
    @AppStorage(PreferenceKeys.autoCopyVerificationCodes) private var autoCopyVerificationCodes = false
    @AppStorage(PreferenceKeys.webGoogleMessagesEnabled) private var googleMessagesEnabled = false
    @AppStorage(PreferenceKeys.webWhatsAppEnabled) private var whatsappEnabled = false
    @State private var clearPromptTab: WebMessagingTab?

    var body: some View {
        @Bindable var model = model
        Form {
            if !model.isAvailable {
                SettingsUnavailableNote()
            }
            Section {
                Toggle("Show messages on this Mac", isOn: $model.showsMessages)
                Toggle("Notify me about new messages", isOn: $model.notifiesMessages)
                    .disabled(!model.showsMessages)
                Toggle("Download pictures automatically", isOn: $model.downloadsPictures)
            }
            .disabled(!model.isAvailable)
            Section("Verification Codes") {
                Toggle("Automatically copy incoming verification codes to Mac clipboard", isOn: $autoCopyVerificationCodes)
            }
            Section("Web Messaging") {
                Toggle("Google Messages for Web", isOn: toggleBinding(for: .googleMessages))
                Toggle("WhatsApp Web", isOn: toggleBinding(for: .whatsapp))
                Text("Each web messaging tab uses its own isolated site data store and stays separate from your Microsoft sign-in.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if model.contactsState?.capable != false {
                Section("Contacts") {
                    Toggle("Use my phone's contacts", isOn: $model.usesPhoneContacts)
                    // While the Mac does not use them the phone's answer is not known.
                    if let contacts = model.contactsState, contacts.access != .pcConsentRequired {
                        SettingsAccessRow(
                            title: "Contacts access",
                            allowed: contacts.access == .granted,
                            pending: model.pendingRequests.contains(.contactsAccess)
                        ) {
                            Task { await model.requestContactsAccess() }
                        }
                    }
                }
                .disabled(!model.isAvailable)
            }
        }
        .settingsPaneForm()
        .onAppear { model.reload() }
        .alert(
            clearPromptTitle,
            isPresented: Binding(get: { clearPromptTab != nil }, set: { if !$0 { clearPromptTab = nil } }),
            presenting: clearPromptTab
        ) { tab in
            Button("Clear Data", role: .destructive) {
                Task { await WebMessagingSettings.clearDataStore(for: tab) }
            }
            Button("Keep Data", role: .cancel) {}
        } message: { _ in
            Text("You can keep your signed-in session for later, or remove all saved cookies and site data for this tab.")
        }
    }

    private func toggleBinding(for tab: WebMessagingTab) -> Binding<Bool> {
        switch tab {
        case .sms:
            return .constant(true)
        case .googleMessages:
            return Binding(
                get: { googleMessagesEnabled },
                set: { enabled in
                    googleMessagesEnabled = enabled
                    if !enabled { clearPromptTab = .googleMessages }
                }
            )
        case .whatsapp:
            return Binding(
                get: { whatsappEnabled },
                set: { enabled in
                    whatsappEnabled = enabled
                    if !enabled { clearPromptTab = .whatsapp }
                }
            )
        }
    }

    private var clearPromptTitle: String {
        switch clearPromptTab {
        case .googleMessages: String(localized: "Clear Google Messages Data?")
        case .whatsapp: String(localized: "Clear WhatsApp Data?")
        case .sms, nil: ""
        }
    }
}
