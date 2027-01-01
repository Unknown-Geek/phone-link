import PhoneLinkKit
import ServiceManagement
import SwiftUI

private let log = AppLog(category: "settings")

/// General: how Phone Link opens and where it shows, what the selected phone shares with this Mac, and
/// the window's appearance.
struct SettingsGeneralPane: View {
    @Environment(SettingsModel.self) private var model
    @Environment(EngineController.self) private var controller
    @Environment(WallpaperModel.self) private var wallpaper
    @Environment(ClipboardShelfModel.self) private var clipboardShelf
    @Environment(EarbudSwitcherModel.self) private var earbuds
    @AppStorage(PreferenceKeys.showMenuBarExtra) private var showMenuBarExtra = true
    @AppStorage(PreferenceKeys.showWindowAtLaunch) private var showWindowAtLaunch = true
    @AppStorage(PreferenceKeys.clipboardShelfShortcut) private var clipboardShelfShortcut = GlobalShortcut.clipboardShelfDefault.rawValue
    @AppStorage(PreferenceKeys.linkRingShortcut) private var linkRingShortcut = GlobalShortcut.linkRingDefault.rawValue
    /// The login item's state as macOS reports it; read when the pane appears and when the app becomes
    /// active (the user changes it in System Settings).
    @State private var loginItem: SMAppService.Status?
    @State private var loginItemFailure: String?

    var body: some View {
        @Bindable var model = model
        @Bindable var wallpaper = wallpaper
        Form {
            Section {
                Toggle(isOn: opensAtLogin) {
                    Text("Open Phone Link at login")
                    if loginItem == .requiresApproval {
                        Text("Allow Phone Link in System Settings › General › Login Items.")
                    }
                }
                if loginItem == .requiresApproval {
                    LabeledContent {
                        Button("Open Login Items Settings") {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                    } label: {
                        EmptyView()
                    }
                }
                Toggle("Open the Phone Link window at launch", isOn: $showWindowAtLaunch)
                Toggle("Show Phone Link in the menu bar", isOn: $showMenuBarExtra)
            }
            Section {
                Toggle(isOn: $model.sharesClipboard) {
                    Text("Share clipboard")
                    if model.clipboardState?.capable == false {
                        Text("This phone doesn't support clipboard sharing.")
                    } else if model.clipboardState?.applicable == false {
                        Text("Clipboard sharing is turned off on this Mac.")
                    } else {
                        Text("Text and images you copy on one device can be pasted on the other.")
                    }
                }
                .disabled(!model.clipboardToggleApplies)
                SettingsRemoteControlRow()
                SettingsMediaControlsRows()
            } header: {
                Text(controller.phone?.name ?? String(localized: "Phone"))
            } footer: {
                if !model.isAvailable {
                    Text("Settings are available once Phone Link is connected.")
                }
            }
            Section {
                if clipboardShelf.settingsAvailable {
                    Toggle(
                        "Keep clipboard history",
                        isOn: Binding(
                            get: { clipboardShelf.settings?.enabled ?? false },
                            set: { clipboardShelf.setHistoryEnabled($0) }
                        )
                    )
                    Toggle(
                        "Exclude one-time codes",
                        isOn: Binding(
                            get: { clipboardShelf.settings?.excludeOtpCodes ?? true },
                            set: { clipboardShelf.setExcludeOtpCodes($0) }
                        )
                    )
                    .disabled(!(clipboardShelf.settings?.enabled ?? false))
                    Stepper(
                        value: Binding(
                            get: { Int(clipboardShelf.settings?.unpinnedLimit ?? 100) },
                            set: { clipboardShelf.setUnpinnedLimit(UInt32(max(20, min(500, $0)))) }
                        ),
                        in: 20...500,
                        step: 10
                    ) {
                        Text("Unpinned item limit: \(Int(clipboardShelf.settings?.unpinnedLimit ?? 100))")
                    }
                    .disabled(!(clipboardShelf.settings?.enabled ?? false))
                }
                Picker("Clipboard Shelf shortcut", selection: $clipboardShelfShortcut) {
                    ForEach(GlobalShortcut.clipboardShelfChoices) { shortcut in
                        Text(shortcut.display).tag(shortcut.rawValue)
                    }
                    Text("Off").tag(GlobalShortcut.disabledRawValue)
                }
            } header: {
                Text("Clipboard History")
            } footer: {
                Text("Pinned items are never removed automatically.")
            }
            Section {
                Picker("Link Ring shortcut", selection: $linkRingShortcut) {
                    ForEach(GlobalShortcut.linkRingChoices) { shortcut in
                        Text(shortcut.display).tag(shortcut.rawValue)
                    }
                    Text("Off").tag(GlobalShortcut.disabledRawValue)
                }
            } header: {
                Text("Link Ring")
            } footer: {
                Text("Opens the Link Ring at the pointer.")
            }
            Section {
                if earbuds.bluetoothOn {
                    Picker("Primary Earbuds", selection: primaryEarbud) {
                        Text("None").tag(String?.none)
                        ForEach(earbuds.devices) { device in
                            Text(device.name).tag(Optional(device.address))
                        }
                    }
                    if earbuds.devices.isEmpty {
                        Text("Pair earbuds in System Settings › Bluetooth first.")
                    } else if earbuds.primaryAddress != nil && earbuds.primaryDevice == nil {
                        Text("This Mac no longer has that earbud paired.")
                    }
                } else {
                    Text("Turn on Bluetooth on this Mac and try again.")
                }
            } header: {
                Text("Bluetooth Earbuds")
            } footer: {
                Text("The Earbuds control connects your chosen earbuds to this Mac or releases them back to your phone.")
            }
            Section {
                Toggle(isOn: $wallpaper.usesAsBackground) {
                    Text("Use phone wallpaper as sidebar background")
                    if wallpaper.transparencyReduced {
                        Text("Shown when Reduce Transparency is off in System Settings › Accessibility › Display.")
                    } else {
                        Text("The phone's wallpaper shows behind the sidebar.")
                    }
                }
            } header: {
                Text("Appearance")
            }
            SettingsUpdatesSection()
        }
        .settingsPaneForm()
        .onAppear {
            loginItem = SMAppService.mainApp.status
            model.reload()
            clipboardShelf.reloadSettings()
            earbuds.refresh()
        }
        // Back from approving the login item in System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem = SMAppService.mainApp.status
        }
        .onChange(of: clipboardShelfShortcut) { _, _ in
            NotificationCenter.default.post(name: .clipboardShelfShortcutChanged, object: nil)
        }
        .onChange(of: linkRingShortcut) { _, _ in
            NotificationCenter.default.post(name: .linkRingShortcutChanged, object: nil)
        }
        .alert(loginItemFailure ?? "", isPresented: loginItemFailurePresented) {
        } message: {
            Text("You can change this in System Settings › General › Login Items.")
        }
    }

    private var opensAtLogin: Binding<Bool> {
        Binding(
            get: { loginItem == .enabled || loginItem == .requiresApproval },
            set: { open in
                do {
                    if open {
                        try SMAppService.mainApp.register()
                    } else {
                        try SMAppService.mainApp.unregister()
                    }
                } catch {
                    log.error("login item not \(open ? "added" : "removed", privacy: .public): \(error: error)")
                    loginItemFailure = open
                        ? String(localized: "Phone Link Couldn't Be Added to Login Items")
                        : String(localized: "Phone Link Couldn't Be Removed from Login Items")
                }
                loginItem = SMAppService.mainApp.status
            }
        )
    }

    private var loginItemFailurePresented: Binding<Bool> {
        Binding(get: { loginItemFailure != nil }, set: { if !$0 { loginItemFailure = nil } })
    }

    private var primaryEarbud: Binding<String?> {
        Binding(
            get: { earbuds.primaryAddress },
            set: { earbuds.setPrimary($0) }
        )
    }
}
