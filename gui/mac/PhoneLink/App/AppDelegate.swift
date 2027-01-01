import AppKit
import PhoneLinkEngine
import PhoneLinkKit
import SwiftUI

private let log = AppLog(category: "app")

/// Builds the app at launch — the OS edges, the engine, its controller and the feature models — and
/// owns what SwiftUI scenes cannot: the main window (opened at launch unless the user turned that off,
/// and on demand), the sign-in and send-files windows (on demand), the Dock icon and main menu (shown
/// only while a window is open), files opened with the app, the Mac's lock, unlock, sleep and wake
/// notifications, the app's active state, and a bounded stop of the phone session when it quits.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let hub: EngineEventHub
    let navigator: AppNavigator
    let edges: SystemEdges
    let controller: EngineController
    let notifications: NotificationsModel
    let deviceStatus: DeviceStatusModel
    let messages: MessagesModel
    let contacts: ContactsModel
    let calls: CallsModel
    let callControl: CallControlModel
    let photos: PhotosModel
    let wallpaper: WallpaperModel
    let remoteSnipping: RemoteSnippingModel
    let fileTransfer: FileTransferModel
    let phoneFilesDomains: PhoneFilesDomains
    let phoneFiles: PhoneFilesModel
    let settings: SettingsModel
    let remoteControl: RemoteControlModel
    let mediaControls: MediaControlsModel
    let hotspot: HotspotModel
    let connectedCamera: ConnectedCameraModel
    let earbuds: EarbudSwitcherModel
    let adbBridge: AdbBridgeModel
    let adbDiscovery: AdbDiscoveryAdapter
    let pairing: PairingModel
    let phoneApps: PhoneAppsModel
    let mirroring: ScreenMirroringModel
    let updates: UpdateModel
    let clipboardShelf: ClipboardShelfModel
    let linkRing: LinkRingModel
    let hotKeyManager = GlobalHotKeyManager()

    private var mainWindow: NSWindow?
    private var signInWindow: NSWindow?
    private var sendFilesWindow: NSWindow?
    private var pairingWindow: NSWindow?
    private var cameraWindow: NSPanel?
    private var incomingCallPanel: NSPanel?
    private var callWindow: NSPanel?
    private var updateWindow: NSWindow?
    private var clipboardShelfPanel: ClipboardShelfPanel?
    private var linkRingPanel: LinkRingPanel?
    private var inboundBannerPanel: NSPanel?
    private var noticePanel: NSPanel?
    private var statusBar: StatusBarController?
    private var shareXPC: PhoneShareXPC?
    private var linkRingAnchor = NSPoint.zero
    private var linkRingGlobalMonitor: Any?
    private var linkRingLocalMonitor: Any?
    private var mirrorWindows: MirrorWindows?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Quitting was answered `terminateLater`; the reply is sent once.
    private var terminationRequested = false
    private var terminationReplied = false

    /// How long quitting waits for the phone session to end.
    private static let stopTimeout: Duration = .seconds(3)

    override init() {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            preconditionFailure("the app runs from its bundle, which has an identifier")
        }

        Self.installLog(bundleID: bundleID)

        let hub = EngineEventHub()
        let navigator = AppNavigator()
        let edges = SystemEdges.live(keychainService: bundleID)
        let engine = Engine(
            store: edges.store,
            lock: edges.lock,
            host: edges.host,
            reachability: edges.reachability,
            events: EventBridge(hub: hub),
            notifier: edges.notifier,
            pasteboard: edges.pasteboard,
            imageCodec: edges.imageCodec,
            pcStatus: edges.pcStatus,
            attachmentImaging: edges.attachmentImaging,
            fileTypes: edges.fileTypes,
            proximity: edges.proximity,
            pcPower: edges.pcPower,
            pcWallpaper: edges.pcWallpaper,
            phoneBluetooth: edges.phoneBluetooth,
            hotspotWifi: edges.hotspotWifi,
            phoneCamera: edges.phoneCamera,
            phoneAppsHost: edges.phoneAppsHost,
            mirrorPresenter: edges.mirrorPresenter,
            dataDir: Self.dataDirectory(bundleID: bundleID).path
        )
        let controller = EngineController(engine: engine, hub: hub)

        self.hub = hub
        self.navigator = navigator
        self.edges = edges
        self.controller = controller
        notifications = NotificationsModel(api: controller.notifications, hub: hub, navigator: navigator)
        deviceStatus = DeviceStatusModel(api: controller.deviceStatus, hub: hub)
        let pasteboard = edges.pasteboard
        messages = MessagesModel(
            api: controller.messaging,
            contacts: controller.contacts,
            hub: hub,
            navigator: navigator,
            copyTransientCode: { code in _ = PasteboardAdapter.writeTransientText(code, to: pasteboard) }
        )
        contacts = ContactsModel(api: controller.contacts, hub: hub, navigator: navigator)
        calls = CallsModel(api: controller.calling, hub: hub, navigator: navigator)
        callControl = CallControlModel(
            api: controller.calling,
            messaging: controller.messaging,
            hub: hub,
            navigator: navigator,
            ringer: CallRinger()
        )
        photos = PhotosModel(api: controller.photos, hub: hub)
        wallpaper = WallpaperModel(api: controller.wallpaper, hub: hub)
        remoteSnipping = RemoteSnippingModel(api: controller.remoteSnipping, hub: hub)
        let fileTransfer = FileTransferModel(api: controller.fileTransfer, hub: hub)
        self.fileTransfer = fileTransfer
        let phoneFilesDomains = PhoneFilesDomains(api: controller.phoneFiles, hub: hub)
        self.phoneFilesDomains = phoneFilesDomains
        phoneFiles = PhoneFilesModel(api: controller.phoneFiles, hub: hub, domains: phoneFilesDomains)
        settings = SettingsModel(
            notifications: controller.notifications,
            messaging: controller.messaging,
            contacts: controller.contacts,
            calling: controller.calling,
            photos: controller.photos,
            clipboard: controller.clipboard,
            deviceStatus: controller.deviceStatus,
            phone: controller.phoneApi,
            hub: hub
        )
        remoteControl = RemoteControlModel(api: controller.remoteControl, hub: hub)
        mediaControls = MediaControlsModel(api: controller.audio, hub: hub)
        hotspot = HotspotModel(api: controller.hotspot, hub: hub)
        connectedCamera = ConnectedCameraModel(
            api: controller.connectedCamera,
            hub: hub,
            activator: CameraExtensionActivator(),
            camera: edges.phoneCamera
        )
        earbuds = EarbudSwitcherModel(switcher: BluetoothEarbudSwitcher())
        let adbDiscovery = AdbDiscoveryAdapter()
        self.adbDiscovery = adbDiscovery
        adbBridge = AdbBridgeModel(
            api: controller.adbBridge,
            startDiscovery: { adbDiscovery.start() },
            stopDiscovery: { adbDiscovery.stop() }
        )
        pairing = PairingModel(api: controller.pairing, hub: hub)
        let phoneApps = PhoneAppsModel(api: controller.phoneApps, hub: hub)
        self.phoneApps = phoneApps
        mirroring = ScreenMirroringModel(
            api: controller.screenMirroring,
            hub: hub,
            appName: { package in phoneApps.storedName(of: package) },
            phoneName: { controller.phone?.name }
        )
        updates = UpdateModel()
        let clipboardShelf = ClipboardShelfModel(api: controller.clipboard, hub: hub)
        self.clipboardShelf = clipboardShelf
        linkRing = LinkRingModel(clipboard: clipboardShelf, fileTransfer: fileTransfer, hub: hub)

        super.init()

        clipboardShelf.presentPanel = { [weak self] in self?.toggleClipboardShelf() }
        linkRing.presentPanel = { [weak self] in self?.showLinkRingPanel() }
        linkRing.dismissPanel = { [weak self] in self?.hideLinkRingPanel() }
        updates.presentWindow = { [weak self] in self?.showUpdateWindow() }
        // The updater quits from a main-actor task. Quitting waits for applicationShouldTerminate's
        // reply in a nested run loop, and that reply comes from main-actor tasks, which cannot run while
        // the updater's task holds the main actor: the app would hang on "Installing". So the quit runs
        // from the run loop, after that task has returned.
        updates.terminate = { NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0) }

        if let queue = PhoneShareQueue.defaultQueue() {
            shareXPC = PhoneShareXPC(queue: queue, sender: fileTransfer, hub: hub)
        } else {
            log.error("share queue unavailable; Finder Share cannot hand files to the app")
        }

        mirrorWindows = MirrorWindows(model: mirroring, presenter: edges.mirrorPresenter) { [unowned self] view in
            AnyView(self.environments(view))
        }

        phoneApps.launcher = { [weak self] target in self?.mirroring.launch(target) }
        let notificationsApi = controller.notifications
        phoneApps.appNotificationsOn = { package in
            // An unreadable setting counts as on: the tile then shows the count it has.
            do {
                let flags = try notificationsApi.appSetting(packageName: package).flags
                return flags.feed || flags.banner
            } catch {
                log.debug("app notification setting not read: \(error: error); its tile shows the count")
                return true
            }
        }

        mirroring.presentFailure = { [weak self] failure in self?.showFailure(failure) }
        mirroring.notifier = edges.notifier
        mirroring.showMainWindow = { [weak self] in self?.showMainWindow() }
        mirroring.showApps = { [weak self] in self?.navigator.show(.apps) }
        edges.mirrorPresenter.onAudioOutputChanged = { [weak self] in self?.mirroring.audioOutputChanged() }
        edges.mirrorPresenter.onPowerSourceChanged = { [weak self] in self?.mirroring.idleInputsChanged() }

        pairing.onPaired = { [weak self] phoneId in
            self?.controller.selectPhone(phoneId)
            self?.pairingWindow?.close()
        }

        connectedCamera.presentControlWindow = { [weak self] shown in self?.showCameraWindow(shown) }
        earbuds.presentFailure = { [weak self] failure in self?.showFailure(failure) }
        adbDiscovery.onEndpointsChanged = { [weak self] endpoints in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.adbBridge.updateDiscoveredLanEndpoints(endpoints) }
            }
        }
        callControl.presentPopup = { [weak self] shown in self?.showIncomingCallPanel(shown) }
        callControl.presentCallWindow = { [weak self] shown in self?.showCallWindow(shown) }
        callControl.canMessage = { [weak self] in self?.messages.isGated == false }
        hotspot.present = { [weak self] outcome in self?.showHotspotOutcome(outcome) }
        edges.hotspotWifi.onNetworkChanged = { [weak self] in self?.hotspot.reload() }

        navigator.presentWindow = { [weak self] in self?.showMainWindow() }
        navigator.presentSignIn = { [weak self] in self?.showSignInWindow() }
        navigator.presentSendFiles = { [weak self] in self?.showSendFilesWindow() }
        navigator.presentPairing = { [weak self] in self?.showPairingWindow() }
        navigator.presentBluetoothSettings = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
                NSWorkspace.shared.open(url)
            }
        }

        controller.onPhoneSelectionNeeded = { [weak self] in self?.showSignInWindow() }
        controller.onSessionSignInDone = { [weak self] in self?.signInWindow?.close() }
        controller.onBringWindowForward = { [weak self] _ in self?.showMainWindow() }

        hub.onEvent { [weak self] event in
            if case .webSignInRequested = event { self?.showSignInWindow() }
        }
        hub.onStart { [weak self] in self?.signInWindow?.close() }
    }

    /// The app's log, in `~/Library/Logs/<bundle id>/`. A log that cannot be opened is reported to
    /// the unified log and the app runs without one.
    private static func installLog(bundleID: String) {
        do {
            try LogArchive.install(bundleID: bundleID)
        } catch {
            log.error("log file not opened: \(error: error); lines go to the unified log only")
        }
    }

    /// The features' stores: the app's folder in Application Support (the engine creates it 0700).
    private static func dataDirectory(bundleID: String) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent(bundleID, isDirectory: true)
    }

    /// Applies every model and controller the views read.
    func environments<V: View>(_ view: V) -> some View {
        view
            .environment(controller)
            .environment(navigator)
            .environment(notifications)
            .environment(deviceStatus)
            .environment(messages)
            .environment(contacts)
            .environment(calls)
            .environment(callControl)
            .environment(photos)
            .environment(wallpaper)
            .environment(remoteSnipping)
            .environment(fileTransfer)
            .environment(phoneFiles)
            .environment(settings)
            .environment(remoteControl)
            .environment(mediaControls)
            .environment(hotspot)
            .environment(connectedCamera)
            .environment(earbuds)
            .environment(adbBridge)
            .environment(pairing)
            .environment(phoneApps)
            .environment(mirroring)
            .environment(updates)
            .environment(clipboardShelf)
            .environment(linkRing)
    }

    /// An action that failed, in a non-modal floating notice so it never blocks the main run loop.
    private func showFailure(_ failure: SettingsFailure) {
        showNotice(title: failure.title, message: failure.message, secondary: nil)
    }

    /// An instant hotspot result, in a non-modal floating notice; one that carries the network
    /// offers to copy its password. Avoids `NSAlert.runModal()`, which deadlocks Quit and Bluetooth
    /// `DispatchQueue.main` calls while open.
    private func showHotspotOutcome(_ outcome: HotspotModel.Outcome) {
        let secondary: (String, () -> Void)? = outcome.manualJoin.map { join in
            (String(localized: "Copy Password"), {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(join.passphrase, forType: .string)
            })
        }
        showNotice(title: outcome.title, message: outcome.message, secondary: secondary)
    }

    private func showNotice(title: String, message: String, secondary: (String, () -> Void)?) {
        let panel = noticePanel ?? makeNoticePanel()
        noticePanel = panel
        let view = OutcomeNoticeView(
            title: title,
            message: message,
            secondaryTitle: secondary?.0,
            onSecondary: { [weak self] in
                secondary?.1()
                self?.noticePanel?.orderOut(nil)
            },
            onDismiss: { [weak self] in
                self?.noticePanel?.orderOut(nil)
            }
        )
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        panel.contentViewController = host
        panel.title = title
        panel.contentViewController?.view.layoutSubtreeIfNeeded()
        placeNoticePanel(panel)
        panel.orderFrontRegardless()
    }

    private func makeNoticePanel() -> NSPanel {
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func placeNoticePanel(_ panel: NSPanel) {
        placeAtTopRight(panel)
        if let banner = inboundBannerPanel, banner.isVisible {
            var origin = panel.frame.origin
            origin.y = banner.frame.minY - panel.frame.height - 8
            panel.setFrameOrigin(origin)
        }
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        edges.notifier.responseHandler = { [weak self] id, userInfo, response in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.controller.notificationResponse(id: id, userInfo: userInfo, response: response)
                }
            }
        }

        let dndGate = PhoneDndSilenceGate(snapshot: deviceStatus.phoneDndSnapshot)
        edges.notifier.shouldSuppressPost = { dndGate.isSilencing }
        let pasteboard = edges.pasteboard
        edges.notifier.autoCopyVerificationCode = { code in
            guard UserDefaults.standard.bool(forKey: PreferenceKeys.autoCopyVerificationCodes) else { return }
            _ = PasteboardAdapter.writeTransientText(code, to: pasteboard)
        }
        edges.notifier.activate()
        earbuds.refresh()
        registerShortcuts()
        observeSystemEvents()
        observeWindows()
        observeInboundBanner()
        showDockBadge()
        let statusBar = StatusBarController(app: self)
        self.statusBar = statusBar
        statusBar.start()
        shareXPC?.start()
        connectedCamera.activateExtension()
        controller.start()
        updates.start()

        let launchedToDrainShare = CommandLine.arguments.contains(PhoneShareQueue.launchArgument)
        if !launchedToDrainShare, UserDefaults.standard.object(forKey: PreferenceKeys.showWindowAtLaunch) as? Bool ?? true {
            showMainWindow()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        controller.setForeground(true)
        earbuds.refresh()
    }

    func applicationDidResignActive(_ notification: Notification) {
        controller.setForeground(false)
    }

    /// Files dropped on the app or opened with it go to the phone, reported by notifications; while
    /// the phone is not offered as a target, the send window says why.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        if fileTransfer.canSend {
            fileTransfer.sendFromOutside(files)
        } else {
            showSendFilesWindow()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    /// Ends the phone session, but never holds up quitting for long: the phone notices a vanished PC.
    /// The two paths race as separate tasks — a task group would wait for the stop anyway, and the
    /// engine's stop does not end when its Swift task is cancelled.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // The collection tray never persists across quits; clear it and dropped-image copies before
        // the async engine stop begins.
        linkRing.clearStagedFiles()
        linkRing.cleanupTemporaryFiles()
        noticePanel?.orderOut(nil)
        if NSApp.modalWindow != nil {
            NSApp.abortModal()
        }
        guard !terminationRequested else { return .terminateLater }
        terminationRequested = true

        Task {
            await controller.stop()
            replyToTermination()
        }
        Task {
            try? await Task.sleep(for: Self.stopTimeout)
            replyToTermination()
        }

        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        linkRing.clearStagedFiles()
        linkRing.cleanupTemporaryFiles()
        noticePanel?.orderOut(nil)
        statusBar?.stop()
        shareXPC?.stop()
    }

    private func replyToTermination() {
        guard !terminationReplied else { return }
        terminationReplied = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    private func observeSystemEvents() {
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { $0.systemEvent(.willSleep) }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.systemEvent(.didWake) }

        // AppKit suspends distributed notifications while the app is not active — nearly always, for a
        // menu bar app — and the block-based registration coalesces them until it is again; these two
        // must arrive when the screen locks or unlocks.
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(
            self,
            selector: #selector(screenLocked(_:)),
            name: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        distributed.addObserver(
            self,
            selector: #selector(screenUnlocked(_:)),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        let shortcut = NotificationCenter.default.addObserver(
            forName: .clipboardShelfShortcutChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.registerShortcuts()
            }
        }
        observers.append((NotificationCenter.default, shortcut))

        let linkRingShortcut = NotificationCenter.default.addObserver(
            forName: .linkRingShortcutChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.registerShortcuts()
            }
        }
        observers.append((NotificationCenter.default, linkRingShortcut))
    }

    private func registerShortcuts() {
        hotKeyManager.register(
            GlobalShortcut.saved(forKey: PreferenceKeys.clipboardShelfShortcut, default: .clipboardShelfDefault),
            for: .clipboardShelf
        ) { [weak self] in
            self?.toggleClipboardShelf()
        }
        hotKeyManager.register(
            GlobalShortcut.saved(forKey: PreferenceKeys.linkRingShortcut, default: .linkRingDefault),
            for: .linkRing
        ) { [weak self] in
            self?.linkRing.toggleFromHotKey()
        }
    }

    @objc private func screenLocked(_ notification: Notification) {
        controller.systemEvent(.screenLocked)
    }

    @objc private func screenUnlocked(_ notification: Notification) {
        controller.systemEvent(.screenUnlocked)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (EngineController) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self.controller)
            }
        }
        observers.append((center, token))
    }

    // MARK: - Windows

    var isMainWindowOpen: Bool {
        mainWindow.map { $0.isVisible || $0.isMiniaturized } ?? false
    }

    func openSettings() {
        NSApp.activate()
        if let item = NSApp.mainMenu?.items.first?.submenu?.items.first(where: { $0.keyEquivalent == "," }),
           let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }

    func showMainWindow() {
        let window = mainWindow ?? makeMainWindow()
        mainWindow = window
        present(window)
    }

    private func makeMainWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: environments(MainWindow())))
        window.title = String(localized: "Phone Link")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 1180, height: 740))
        window.contentMinSize = NSSize(width: 1000, height: 640)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("PhoneLinkMainWindow")
        // Where the user left it; centred only the first time.
        if !window.setFrameUsingName("PhoneLinkMainWindow") {
            window.center()
        }
        return window
    }

    func showSignInWindow() {
        let window = signInWindow ?? makeSignInWindow()
        signInWindow = window
        present(window)
    }

    private func makeSignInWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: environments(SignInView())))
        window.title = String(localized: "Sign In")
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    /// The window that pairs a new phone (from Settings); closing it ends the session.
    func showPairingWindow() {
        let window = pairingWindow ?? makePairingWindow()
        pairingWindow = window
        present(window)
    }

    private func makePairingWindow() -> NSWindow {
        let view = PairingView(onCancel: { [weak self] in self?.pairingWindow?.close() })
            .padding(28)
            .frame(width: 480, height: 520)
            .onDisappear { [weak self] in self?.pairing.cancel() }
        let window = NSWindow(contentViewController: NSHostingController(rootView: environments(view)))
        window.title = String(localized: "Pair a New Phone")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    func showSendFilesWindow() {
        let window = sendFilesWindow ?? makeSendFilesWindow()
        sendFilesWindow = window
        present(window)
    }

    private func makeSendFilesWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: environments(SendFilesView())))
        window.title = String(localized: "Send Files")
        window.styleMask = [.titled, .closable]
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    /// The update window, opened by a check that found a release and by Check for Updates.
    func showUpdateWindow() {
        let window = updateWindow ?? makeUpdateWindow()
        updateWindow = window
        present(window)
    }

    private func makeUpdateWindow() -> NSWindow {
        let view = UpdateView(close: { [weak self] in self?.updateWindow?.close() })
        let window = NSWindow(contentViewController: NSHostingController(rootView: environments(view)))
        window.title = String(localized: "Software Update")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    /// The camera control window: a floating panel over the app that uses the camera, shown while the
    /// phone's camera streams; closing it closes the stream.
    private func showCameraWindow(_ shown: Bool) {
        guard shown else {
            cameraWindow?.orderOut(nil)
            return
        }

        let panel = cameraWindow ?? makeCameraWindow()
        cameraWindow = panel
        panel.orderFrontRegardless()
    }

    private func makeCameraWindow() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 200),
            styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: true
        )
        panel.contentViewController = NSHostingController(rootView: environments(CameraControlView()))
        panel.title = controller.phone.map { String(localized: "\($0.name) Camera") } ?? String(localized: "Phone Camera")
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.setFrameAutosaveName("PhoneLinkCameraWindow")
        panel.center()

        let close = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.connectedCamera.closeControlWindow()
            }
        }
        observers.append((NotificationCenter.default, close))
        return panel
    }

    /// The incoming-call popup: a borderless panel at the top right of the screen, over every app and
    /// Space, shown while a call rings that the user has not hidden.
    private func showIncomingCallPanel(_ shown: Bool) {
        guard shown else {
            incomingCallPanel?.orderOut(nil)
            return
        }

        let panel = incomingCallPanel ?? makeIncomingCallPanel()
        incomingCallPanel = panel
        placeAtTopRight(panel)
        panel.orderFrontRegardless()
    }

    private func makeIncomingCallPanel() -> NSPanel {
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 376, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        let host = NSHostingController(rootView: environments(IncomingCallView()))
        host.sizingOptions = [.preferredContentSize]
        panel.contentViewController = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.title = String(localized: "Incoming Call")

        // A second ringing call grows the panel; it stays at the top right.
        let resize = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.placeAtTopRight(panel)
            }
        }
        observers.append((NotificationCenter.default, resize))
        return panel
    }

    private func placeAtTopRight(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: visible.maxX - size.width - 12, y: visible.maxY - size.height - 12))
    }

    // MARK: - Inbound Files

    /// Keeps the received-file card in step with `FileTransferModel.inboundFiles`: shown while files
    /// are there, hidden when the card is dismissed or its auto-dismiss ends.
    private func observeInboundBanner() {
        withObservationTracking {
            _ = fileTransfer.showsInboundBanner
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observeInboundBanner()
                self.syncInboundBannerPanel()
            }
        }
        syncInboundBannerPanel()
    }

    private func syncInboundBannerPanel() {
        guard fileTransfer.showsInboundBanner else {
            inboundBannerPanel?.orderOut(nil)
            return
        }
        let panel = inboundBannerPanel ?? makeInboundBannerPanel()
        inboundBannerPanel = panel
        panel.contentViewController?.view.layoutSubtreeIfNeeded()
        placeAtTopRight(panel)
        panel.orderFrontRegardless()
    }

    private func makeInboundBannerPanel() -> NSPanel {
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        let host = NSHostingController(rootView: environments(InboundFileBanner()))
        host.sizingOptions = [.preferredContentSize]
        panel.contentViewController = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.title = String(localized: "Files received")

        let resize = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.inboundBannerPanel else { return }
                self.placeAtTopRight(panel)
            }
        }
        observers.append((NotificationCenter.default, resize))
        return panel
    }

    // MARK: - Clipboard Shelf

    func toggleClipboardShelf() {
        if let panel = clipboardShelfPanel, panel.isVisible {
            panel.orderOut(nil)
        } else {
            showClipboardShelf()
        }
    }

    func showClipboardShelf() {
        let panel: ClipboardShelfPanel
        if let existing = clipboardShelfPanel {
            panel = existing
        } else {
            panel = ClipboardShelfWindow.make(
                rootView: environments(
                    ClipboardShelfView(onDismiss: { [weak self] in self?.clipboardShelfPanel?.orderOut(nil) })
                )
            )
            clipboardShelfPanel = panel
        }
        clipboardShelf.panelOpened()
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    // MARK: - Link Ring

    private func showLinkRingPanel() {
        linkRingAnchor = NSEvent.mouseLocation
        earbuds.refresh()
        let panel: LinkRingPanel
        if let existing = linkRingPanel {
            panel = existing
            panel.setContentSize(LinkRingLayout.panelSize(hasDetail: linkRing.detail != nil))
        } else {
            let view = LinkRingView(onSizeChange: { [weak self] size in
                self?.resizeLinkRing(to: size)
            })
            panel = LinkRingWindow.make(rootView: environments(view))
            linkRingPanel = panel
        }
        LinkRingWindow.place(panel, ringCenter: linkRingAnchor, screen: NSScreen.main)
        installLinkRingMonitors()
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    private func hideLinkRingPanel() {
        removeLinkRingMonitors()
        linkRingPanel?.orderOut(nil)
    }

    private func resizeLinkRing(to size: NSSize) {
        guard let panel = linkRingPanel, panel.frame.size != size else { return }
        panel.setContentSize(size)
        LinkRingWindow.place(panel, ringCenter: linkRingAnchor, screen: NSScreen.main)
    }

    private func installLinkRingMonitors() {
        removeLinkRingMonitors()
        linkRingGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self,
                          let panel = self.linkRingPanel,
                          panel.isVisible,
                          !panel.frame.contains(NSEvent.mouseLocation)
                    else {
                        return
                    }
                    _ = self.linkRing.requestDismiss(.clickOutside)
                }
            }
        }
        linkRingLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let consume = MainActor.assumeIsolated { () -> Bool in
                guard let self, let panel = self.linkRingPanel, panel.isVisible else { return false }
                if event.window !== panel {
                    _ = self.linkRing.requestDismiss(.clickOutside)
                }
                return false
            }
            return consume ? nil : event
        }
    }

    private func removeLinkRingMonitors() {
        if let linkRingGlobalMonitor {
            NSEvent.removeMonitor(linkRingGlobalMonitor)
        }
        if let linkRingLocalMonitor {
            NSEvent.removeMonitor(linkRingLocalMonitor)
        }
        linkRingGlobalMonitor = nil
        linkRingLocalMonitor = nil
    }

    /// The call window: a floating panel for the calls placed or answered on this Mac. Closing it
    /// hides it; the calls go on on the phone.
    private func showCallWindow(_ shown: Bool) {
        guard shown else {
            callWindow?.orderOut(nil)
            return
        }

        let panel = callWindow ?? makeCallWindow()
        callWindow = panel
        panel.orderFrontRegardless()
    }

    private func makeCallWindow() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 300),
            styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: true
        )
        let host = NSHostingController(rootView: environments(CallWindowView()))
        host.sizingOptions = [.preferredContentSize]
        panel.contentViewController = host
        panel.title = String(localized: "Phone Call")
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.setFrameAutosaveName("PhoneLinkCallWindow")
        if !panel.setFrameUsingName("PhoneLinkCallWindow") {
            panel.center()
        }
        return panel
    }

    private func present(_ window: NSWindow) {
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        let promoted = NSApp.activationPolicy() != .regular
        if promoted {
            NSApp.setActivationPolicy(.regular)
        }
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if promoted {
            DispatchQueue.main.async {
                window.orderFrontRegardless()
                window.makeKeyAndOrderFront(nil)
                NSApp.activate()
            }
        }
    }

    /// The Dock icon and the main menu follow the app's windows — the main, sign-in and Settings
    /// windows, not panels such as alerts: shown when one becomes key, hidden when the last one closes.
    private func observeWindows() {
        let center = NotificationCenter.default
        let key = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                if let window, Self.isAppWindow(window), NSApp.activationPolicy() != .regular {
                    NSApp.setActivationPolicy(.regular)
                }
            }
        }

        let close = center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let closing, Self.isAppWindow(closing) else { return }
                let open = NSApp.windows.filter { $0 !== closing && $0.isVisible && Self.isAppWindow($0) }
                if open.isEmpty {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }

        observers.append((center, key))
        observers.append((center, close))
    }

    private static func isAppWindow(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && !(window is NSPanel)
    }

    /// The Dock icon's badge (`DockBadge`), set now and again whenever a count it is made of changes.
    private func showDockBadge() {
        let label = withObservationTracking {
            DockBadge.label(DockBadge.Sections(
                messages: messages.showsConversations ? messages.unreadCount : nil,
                calls: calls.showsHistory ? calls.badgeCount : nil,
                notifications: notifications.content == .list ? notifications.notifications.map(\.openTarget) : []
            ))
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.showDockBadge()
            }
        }

        NSApp.dockTile.badgeLabel = label
    }
}

/// A non-modal floating notice for action outcomes and errors (replaces blocking `NSAlert.runModal()`
/// so alerts stay visible in menu-bar-only mode and never trap Quit or `DispatchQueue.main`).
private struct OutcomeNoticeView: View {
    let title: String
    let message: String
    let secondaryTitle: String?
    let onSecondary: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let secondaryTitle {
                    Button(secondaryTitle, action: onSecondary)
                }
                Button("OK", action: onDismiss)
                    .keyboardShortcut(.defaultAction)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// A borderless panel that takes clicks and keys like a titled one (a borderless window cannot become
/// key on its own), without activating the app.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
