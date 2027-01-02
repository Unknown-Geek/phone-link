import AppKit
import PhoneLinkKit

/// Owns the menu bar `NSStatusItem` so clicking it brings the main Phone Link window to the front
/// when it is already open (or minimized), and opens the dropdown menu when it is closed.
/// Right-clicking always opens the dropdown menu.
@MainActor
final class StatusBarController: NSObject {
    private unowned let app: AppDelegate
    private var statusItem: NSStatusItem?
    private var defaultsObserver: NSObjectProtocol?

    init(app: AppDelegate) {
        self.app = app
        super.init()
    }

    func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(named: "MenuBarIcon")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageOnly
            button.toolTip = String(localized: "Phone Link")
            button.setAccessibilityLabel(String(localized: "Phone Link"))
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        syncVisibility()

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncVisibility()
            }
        }
    }

    func stop() {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
            self.defaultsObserver = nil
        }
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    private func syncVisibility() {
        let shown = UserDefaults.standard.object(forKey: PreferenceKeys.showMenuBarExtra) as? Bool ?? true
        statusItem?.isVisible = shown
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let isRightClick = NSApp.currentEvent?.type == .rightMouseUp
        if !isRightClick, app.isMainWindowOpen {
            app.showMainWindow()
            return
        }
        showMenu()
    }

    private func showMenu() {
        guard let statusItem, let button = statusItem.button else { return }
        let menu = buildMenu()
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        switch app.controller.phase {
        case .running:
            addPhoneStatusItems(to: menu)
        case .idle, .starting:
            menu.addItem(infoItem(String(localized: "Connecting…")))
        case .webSignIn, .accountRemoved:
            menu.addItem(infoItem(String(localized: "Sign In to Continue")))
            menu.addItem(actionItem(String(localized: "Sign In…")) { [weak app] in app?.navigator.showSignIn() })
        case .signedOut:
            menu.addItem(infoItem(String(localized: "Signed Out")))
            menu.addItem(actionItem(String(localized: "Sign In…")) { [weak app] in app?.controller.start() })
        case .selectingPhone:
            menu.addItem(infoItem(String(localized: "Choose a Phone")))
            menu.addItem(actionItem(String(localized: "Choose Phone…")) { [weak app] in app?.navigator.showSignIn() })
        case .failed:
            menu.addItem(infoItem(String(localized: "Couldn't Connect")))
            menu.addItem(actionItem(String(localized: "Try Again")) { [weak app] in app?.controller.start() })
        }

        menu.addItem(.separator())
        menu.addItem(actionItem(String(localized: "Open Phone Link")) { [weak app] in app?.navigator.showWindow() })
        menu.addItem(actionItem(String(localized: "Settings…"), keyEquivalent: ",") { [weak app] in app?.openSettings() })

        let moreItem = NSMenuItem(title: String(localized: "More"), action: nil, keyEquivalent: "")
        let moreMenu = NSMenu()
        moreMenu.autoenablesItems = false
        moreMenu.addItem(actionItem(String(localized: "Connection Health…")) { [weak app] in app?.navigator.showConnectionHealth() })
        if app.updates.isEnabled {
            if let release = app.updates.offered {
                let title = String(localized: "Update to Phone Link \(release.version.description)…")
                moreMenu.addItem(actionItem(title) { [weak app] in app?.updates.showWindow() })
            } else {
                moreMenu.addItem(actionItem(String(localized: "Check for Updates…")) { [weak app] in app?.updates.checkNow() })
            }
        }
        moreMenu.addItem(actionItem(String(localized: "About Phone Link")) { AboutPanel.show() })
        moreItem.submenu = moreMenu
        menu.addItem(moreItem)

        menu.addItem(.separator())
        menu.addItem(actionItem(String(localized: "Quit Phone Link"), keyEquivalent: "q") { NSApp.terminate(nil) })
        return menu
    }

    private func addPhoneStatusItems(to menu: NSMenu) {
        let controller = app.controller
        let deviceStatus = app.deviceStatus
        let hotspot = app.hotspot
        let files = app.fileTransfer
        let phoneFiles = app.phoneFiles
        let mirroring = app.mirroring
        let earbuds = app.earbuds
        let media = app.mediaControls

        let lines = deviceStatus.lines
        let battery = lines.first { $0.id == .battery }?.text
        let networkParts = lines.filter { $0.id == .cellular || $0.id == .wifi || $0.id == .metered }
        let header = battery.map { "\(headerText()) · \($0)" } ?? headerText()
        menu.addItem(infoItem(header))

        if !controller.connected, !controller.allFeaturesDisabled, let failure = controller.connectFailure {
            menu.addItem(infoItem(failure))
        }
        if controller.needsAppUpdate {
            menu.addItem(infoItem(String(localized: "Update Phone Link on this Mac.")))
        }
        if controller.needsLinkToWindowsUpdate {
            menu.addItem(infoItem(String(localized: "Update Link to Windows on your phone.")))
        }
        if !networkParts.isEmpty {
            menu.addItem(infoItem(networkParts.map(\.text).joined(separator: " · ")))
        } else if lines.isEmpty {
            menu.addItem(infoItem(String(localized: "Phone Status Unavailable")))
        }

        let hasControls = deviceStatus.doNotDisturb != nil
            || deviceStatus.ringer != nil
            || hotspot.item != nil
            || deviceStatus.ringMyPhone != nil
            || files.canSend
            || phoneFiles.canShowInFinder
            || mirroring.isOffered
            || earbuds.tile != nil

        if hasControls {
            menu.addItem(.separator())
            if let dnd = deviceStatus.doNotDisturb {
                if let isOn = dnd.isOn {
                    let item = actionItem(dnd.title, symbol: "moon") { deviceStatus.toggleDoNotDisturb() }
                    item.state = isOn ? .on : .off
                    item.isEnabled = dnd.isEnabled
                    menu.addItem(item)
                } else {
                    menu.addItem(infoItem(dnd.title, symbol: "moon"))
                }
            }
            if let ringer = deviceStatus.ringer {
                let item = actionItem(ringer.title, symbol: ringer.symbol) {
                    deviceStatus.cycleRingerMode()
                }
                item.isEnabled = ringer.isEnabled
                menu.addItem(item)
            }
            if let hotspotItem = hotspot.item {
                switch hotspotItem {
                case .connect, .connected:
                    let item = actionItem(String(localized: "Phone Hotspot"), symbol: "personalhotspot") {
                        hotspot.toggle()
                    }
                    item.state = hotspotItem == .connected ? .on : .off
                    menu.addItem(item)
                case let .working(work):
                    menu.addItem(infoItem(work.text, symbol: "personalhotspot"))
                }
            }
            if let ring = deviceStatus.ringMyPhone {
                if ring.isRinging {
                    menu.addItem(infoItem(ring.title, symbol: ring.symbol))
                    if let stop = ring.stopTitle {
                        menu.addItem(actionItem(stop, symbol: "bell.slash") { deviceStatus.stopRinging() })
                    }
                } else {
                    let item = actionItem(ring.title, symbol: ring.symbol) { deviceStatus.ringPhone() }
                    item.isEnabled = ring.isEnabled
                    menu.addItem(item)
                }
            }
            if files.canSend {
                menu.addItem(actionItem(String(localized: "Send Files to Phone…"), symbol: "arrow.up.doc") { [weak app] in
                    // Run after NSMenu finishes dismissing so activation and front ordering aren't overridden.
                    DispatchQueue.main.async {
                        app?.navigator.showSendFiles()
                    }
                })
            }
            if phoneFiles.canShowInFinder {
                menu.addItem(actionItem(String(localized: "Show in Finder"), symbol: "folder") {
                    DispatchQueue.main.async {
                        Task { await phoneFiles.showInFinder() }
                    }
                })
            }
            if mirroring.isOffered {
                menu.addItem(actionItem(String(localized: "Open Phone Screen"), symbol: "iphone") {
                    DispatchQueue.main.async {
                        if NSApp.activationPolicy() != .regular {
                            NSApp.setActivationPolicy(.regular)
                        }
                        NSApp.activate(ignoringOtherApps: true)
                        mirroring.openPhoneScreen()
                    }
                })
            }
            if let tile = earbuds.tile {
                let title = tile.state.map { "\(tile.title) (\($0))" } ?? tile.title
                let item = actionItem(title, symbol: tile.symbol) { earbuds.toggle() }
                item.state = tile.isOn ? .on : .off
                item.isEnabled = tile.isEnabled
                menu.addItem(item)
            }
        }

        if media.isShown, let session = media.selected {
            menu.addItem(.separator())
            let track = infoItem(session.title, subtitle: session.subtitle)
            track.image = MenuArtwork.thumbnail(session.albumArt)
            menu.addItem(track)
            menu.addItem(actionItem(
                session.playing ? String(localized: "Pause") : String(localized: "Play"),
                symbol: session.playing ? "pause.fill" : "play.fill"
            ) { media.playPause() })
            menu.addItem(actionItem(String(localized: "Next Track"), symbol: "forward.fill") { media.next() })
            menu.addItem(actionItem(String(localized: "Previous Track"), symbol: "backward.fill") { media.previous() })
            if media.offersPicker {
                let pickerItem = NSMenuItem(title: String(localized: "Control"), action: nil, keyEquivalent: "")
                pickerItem.image = NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)
                let submenu = NSMenu()
                submenu.autoenablesItems = false
                for candidate in media.sessions {
                    let choice = actionItem(candidate.appName) { media.select(candidate.id) }
                    choice.state = candidate.id == session.id ? .on : .off
                    submenu.addItem(choice)
                }
                pickerItem.submenu = submenu
                menu.addItem(pickerItem)
            }
        }
    }

    private func headerText() -> String {
        let name = app.controller.phone?.name ?? String(localized: "Phone")
        return if app.controller.allFeaturesDisabled {
            String(localized: "\(name) · Link to Windows Turned Off")
        } else if app.controller.connected {
            String(localized: "\(name) · Connected")
        } else {
            String(localized: "\(name) · Not Connected")
        }
    }

    private func infoItem(_ title: String, subtitle: String? = nil, symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        apply(subtitle: subtitle, symbol: symbol, to: item)
        return item
    }

    private func actionItem(
        _ title: String,
        subtitle: String? = nil,
        symbol: String? = nil,
        keyEquivalent: String = "",
        handler: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let item = ActionMenuItem(title: title, keyEquivalent: keyEquivalent, handler: handler)
        apply(subtitle: subtitle, symbol: symbol, to: item)
        return item
    }

    private func apply(subtitle: String?, symbol: String?, to item: NSMenuItem) {
        if let subtitle, !subtitle.isEmpty {
            if #available(macOS 14.4, *) {
                item.subtitle = subtitle
            } else {
                item.title = "\(item.title) — \(subtitle)"
            }
        }
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
    }
}

@MainActor
private final class ActionMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, keyEquivalent: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: keyEquivalent)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func invoke() {
        handler()
    }
}
