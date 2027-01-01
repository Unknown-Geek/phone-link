import PhoneLinkEngine
import PhoneLinkKit
import SwiftUI

/// The main window: a sidebar of the phone and its sections, then the section's own columns — Messages,
/// Notifications, Calls and Contacts are list-detail (three columns with the sidebar), Photos and Apps
/// are grids (two).
/// Until the engine runs, the window shows where the start is instead.
struct MainWindow: View {
    @Environment(EngineController.self) private var controller
    @Environment(AppNavigator.self) private var navigator
    @AppStorage(PreferenceKeys.messagesCompactLayout) private var messagesCompactLayout = false

    private var isCompactMessages: Bool {
        controller.phase == .running && navigator.section == .messages && messagesCompactLayout
    }

    var body: some View {
        @Bindable var navigator = navigator
        Group {
            if controller.phase == .running {
                switch navigator.section {
                case .messages:
                    MessagesWorkspace(selection: $navigator.section, compactLayout: $messagesCompactLayout)
                case .notifications:
                    NavigationSplitView {
                        Sidebar(selection: $navigator.section)
                    } content: {
                        NotificationListColumn()
                    } detail: {
                        NotificationDetailColumn()
                    }
                case .calls:
                    NavigationSplitView {
                        Sidebar(selection: $navigator.section)
                    } content: {
                        CallListColumn()
                    } detail: {
                        CallDetailColumn()
                    }
                case .contacts:
                    NavigationSplitView {
                        Sidebar(selection: $navigator.section)
                    } content: {
                        ContactListColumn()
                    } detail: {
                        ContactDetailColumn()
                    }
                case .photos:
                    NavigationSplitView {
                        Sidebar(selection: $navigator.section)
                    } detail: {
                        PhotoGridColumn()
                    }
                case .apps:
                    NavigationSplitView {
                        Sidebar(selection: $navigator.section)
                    } detail: {
                        AppsColumn()
                    }
                }
            } else {
                EngineStateView()
            }
        }
        // Room for the sidebar, a list and a readable conversation; and for the phone area, four
        // sections, a transfer and what plays, all at once. Compact Messages hides the sidebar.
        .frame(minWidth: isCompactMessages ? 380 : 1000, minHeight: isCompactMessages ? 560 : 640)
    }
}

/// Messages workspace supporting Wide Split View (3 columns), Compact Mode (single-column push/pop
/// without the app sidebar), and optional isolated web messaging tabs.
private struct MessagesWorkspace: View {
    @Binding var selection: AppSection
    @Binding var compactLayout: Bool
    @Environment(MessagesModel.self) private var messages
    @Environment(AppNavigator.self) private var navigator
    @AppStorage(PreferenceKeys.webGoogleMessagesEnabled) private var googleMessagesEnabled = false
    @AppStorage(PreferenceKeys.webWhatsAppEnabled) private var whatsappEnabled = false
    @AppStorage(PreferenceKeys.messagesActiveWebTab) private var activeWebTabRaw = WebMessagingTab.sms.rawValue
    @State private var showingCompactDetail = false

    private var enabledTabs: [WebMessagingTab] {
        WebMessagingSettings.enabledTabs(googleMessages: googleMessagesEnabled, whatsapp: whatsappEnabled)
    }

    private var activeTab: WebMessagingTab {
        let selected = WebMessagingTab(rawValue: activeWebTabRaw) ?? .sms
        return WebMessagingSettings.effectiveTab(
            selected: selected,
            googleMessages: googleMessagesEnabled,
            whatsapp: whatsappEnabled
        )
    }

    private var tabBinding: Binding<WebMessagingTab> {
        Binding(
            get: { activeTab },
            set: { activeWebTabRaw = $0.rawValue }
        )
    }

    var body: some View {
        Group {
            if compactLayout {
                compactBody
            } else {
                splitBody
            }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    compactLayout.toggle()
                } label: {
                    Label(
                        compactLayout ? String(localized: "Wide Split View") : String(localized: "Compact Mode"),
                        systemImage: compactLayout ? "sidebar.left" : "rectangle.leadinghalf.inset.filled"
                    )
                }
                .help(compactLayout ? String(localized: "Wide Split View") : String(localized: "Compact Mode"))
            }
        }
        .onChange(of: navigator.conversationRequest, initial: true) { _, request in
            guard let request else { return }
            activeWebTabRaw = WebMessagingTab.sms.rawValue
            if compactLayout {
                messages.select(request)
                showingCompactDetail = true
                navigator.conversationRequest = nil
            }
        }
        .onChange(of: navigator.messageRequest, initial: true) { _, request in
            guard let request else { return }
            activeWebTabRaw = WebMessagingTab.sms.rawValue
            if compactLayout {
                messages.write(to: request)
                showingCompactDetail = true
                navigator.messageRequest = nil
            }
        }
        .onChange(of: messages.detail) { oldValue, newValue in
            if compactLayout, newValue != nil, newValue != oldValue {
                showingCompactDetail = true
            } else if newValue == nil {
                showingCompactDetail = false
            }
        }
        .onChange(of: compactLayout) { _, isCompact in
            if isCompact {
                showingCompactDetail = messages.detail != nil
            }
        }
    }

    @ViewBuilder
    private var tabPickerBar: some View {
        if enabledTabs.count > 1 {
            VStack(spacing: 0) {
                Picker("Messaging Provider", selection: tabBinding) {
                    ForEach(enabledTabs) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
            }
            .background(.bar)
        }
    }

    private var splitBody: some View {
        NavigationSplitView {
            Sidebar(selection: $selection)
        } content: {
            if activeTab == .sms {
                VStack(spacing: 0) {
                    tabPickerBar
                    ConversationListColumn()
                }
            } else {
                VStack(spacing: 0) {
                    tabPickerBar
                    ContentUnavailableView(
                        activeTab.title,
                        systemImage: "globe",
                        description: Text("Showing \(activeTab.title) in the detail pane.")
                    )
                }
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
            }
        } detail: {
            if activeTab == .sms {
                ConversationDetailColumn()
            } else {
                WebMessagingTabView(tab: activeTab)
                    .id(activeTab)
            }
        }
    }

    private var compactBody: some View {
        VStack(spacing: 0) {
            tabPickerBar
            if activeTab == .sms {
                NavigationStack {
                    ConversationListColumn(isCompact: true)
                        .navigationDestination(isPresented: $showingCompactDetail) {
                            ConversationDetailColumn()
                        }
                }
                .onChange(of: showingCompactDetail) { wasShowing, isShowing in
                    if wasShowing && !isShowing && messages.detail != nil {
                        messages.select(nil)
                    }
                }
            } else {
                WebMessagingTabView(tab: activeTab)
                    .id(activeTab)
            }
        }
    }
}

/// The sidebar: the phone (its status and controls) on top, whatever section is selected; the
/// sections below; and at the bottom what is happening now (a transfer, what plays on the phone).
/// The phone's wallpaper shows behind it while the user keeps it on. Its toolbar has the Settings button.
private struct Sidebar: View {
    @Binding var selection: AppSection
    @Environment(MessagesModel.self) private var messages
    @Environment(NotificationsModel.self) private var notifications
    @Environment(PhoneAppsModel.self) private var phoneApps
    @Environment(ContactsModel.self) private var contacts
    @Environment(CallsModel.self) private var calls

    /// The sections listed: Calls only for an Android phone with calling, Contacts only for a phone
    /// that syncs its contacts, Apps only while the phone opens its apps on this Mac.
    private var sections: [AppSection] {
        AppSection.allCases.filter { section in
            switch section {
            case .calls: calls.isViewVisible
            case .contacts: contacts.isViewVisible
            case .apps: phoneApps.isViewVisible
            case .notifications, .messages, .photos: true
            }
        }
    }

    var body: some View {
        List(selection: Binding<AppSection?>(get: { selection }, set: { if let s = $0 { selection = s } })) {
            ForEach(sections) { section in
                Label(section.title, systemImage: section.symbol)
                    .badge(badge(for: section))
                    .tag(section)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PhoneArea()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarActivity()
        }
        .phoneWallpaperBackground()
        .navigationSplitViewColumnWidth(min: 320, ideal: 320, max: 380)
        .modifier(SettingsToolbarButton())
        .onChange(of: phoneApps.isViewVisible) { _, visible in
            if !visible && selection == .apps {
                selection = .messages
            }
        }
        .onChange(of: calls.isViewVisible) { _, visible in
            if !visible && selection == .calls {
                selection = .messages
            }
        }
        .onChange(of: contacts.isViewVisible) { _, visible in
            if !visible && selection == .contacts {
                selection = .messages
            }
        }
    }

    private func badge(for section: AppSection) -> Int {
        switch section {
        case .messages: messages.unreadCount
        case .notifications: notifications.badgeCount
        case .calls: calls.badgeCount
        case .contacts, .photos, .apps: 0
        }
    }
}

/// The sidebar's Settings button, at the trailing end of the sidebar's part of the toolbar. Before
/// macOS 26 a toolbar has no flexible space, so there the button follows the window controls.
private struct SettingsToolbarButton: ViewModifier {
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.toolbar {
                ToolbarSpacer(.flexible)
                ToolbarItem { button }
            }
        } else {
            content.toolbar {
                ToolbarItem { button }
            }
        }
    }

    private var button: some View {
        Button {
            openSettings()
        } label: {
            Label("Settings", systemImage: "gearshape")
        }
        .help("Settings")
    }
}

/// What the window shows while the engine is not running.
private struct EngineStateView: View {
    @Environment(EngineController.self) private var controller
    @Environment(AppNavigator.self) private var navigator

    var body: some View {
        switch controller.phase {
        case .idle, .starting:
            ProgressView("Connecting to your phone…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .webSignIn:
            ContentUnavailableView {
                Label("Sign In to Continue", systemImage: "person.crop.circle")
            } description: {
                Text("Finish signing in to your Microsoft account in the sign-in window.")
            } actions: {
                Button("Show Sign-In") { navigator.showSignIn() }
                    .buttonStyle(.borderedProminent)
            }
        case .signedOut:
            ContentUnavailableView {
                Label("Signed Out", systemImage: "person.crop.circle")
            } description: {
                Text("Sign in with the Microsoft account your phone uses with Link to Windows.")
            } actions: {
                Button("Sign In") { controller.start() }
                    .buttonStyle(.borderedProminent)
            }
        case .selectingPhone:
            ContentUnavailableView {
                Label("Choose Your Phone", systemImage: "iphone")
            } description: {
                PhonePickerView()
                    .frame(maxWidth: 360)
            }
        case let .failed(message):
            ContentUnavailableView {
                Label("Phone Link Couldn't Connect", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { controller.start() }
                    .buttonStyle(.borderedProminent)
            }
        case .accountRemoved:
            ContentUnavailableView {
                Label("Sign In Again", systemImage: "person.crop.circle.badge.exclamationmark")
            } description: {
                Text("This Mac was removed from your Microsoft account's devices.")
            } actions: {
                Button("Sign In") { controller.start() }
                    .buttonStyle(.borderedProminent)
            }
        case .running:
            // The window shows the sections while the engine runs.
            EmptyView()
        }
    }
}
