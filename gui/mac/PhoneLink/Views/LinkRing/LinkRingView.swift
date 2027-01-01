import AppKit
import Carbon.HIToolbox
import PhoneLinkEngine
import PhoneLinkKit
import SwiftUI
import UniformTypeIdentifiers

/// The Link Ring: five fixed wedges around a center disc, with an attached card for the selected
/// segment. Escape closes a card first, then the ring; clicking outside closes it unless a card is
/// open or a drag is hovering a drop zone.
struct LinkRingView: View {
    @Environment(LinkRingModel.self) private var model
    @Environment(FileTransferModel.self) private var files
    @Environment(NotificationsModel.self) private var notifications
    let onSizeChange: (NSSize) -> Void

    @State private var keyMonitor: Any?

    var body: some View {
        HStack(spacing: 0) {
            ring
                .frame(width: LinkRingLayout.ringSize, height: LinkRingLayout.ringSize)
            if let detail = model.detail {
                detailCard(detail)
                    .frame(width: LinkRingLayout.detailWidth, height: LinkRingLayout.ringSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .onAppear {
            installKeyMonitor()
            onSizeChange(LinkRingLayout.panelSize(hasDetail: model.detail != nil))
        }
        .onDisappear {
            removeKeyMonitor()
        }
        .onChange(of: model.detail) { _, detail in
            onSizeChange(LinkRingLayout.panelSize(hasDetail: detail != nil))
        }
        .onChange(of: model.isPresented) { _, presented in
            if presented {
                installKeyMonitor()
            } else {
                removeKeyMonitor()
            }
        }
    }

    // MARK: - Ring

    private var ring: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let outer = size * 0.455
            let inner = outer * 0.51
            let midRadius = (inner + outer) / 2
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: outer * 2 + 16, height: outer * 2 + 16)
                    .shadow(color: .black.opacity(0.28), radius: 18, y: 6)

                ForEach(Array(LinkRingZone.allCases.enumerated()), id: \.element) { index, zone in
                    let start = Angle.degrees(-90 + Double(index) * 72 + 2.5)
                    let end = Angle.degrees(-90 + Double(index + 1) * 72 - 2.5)
                    let middle = Angle.degrees(-90 + (Double(index) + 0.5) * 72)
                    let wedge = LinkRingWedge(
                        startAngle: start,
                        endAngle: end,
                        innerRadius: inner,
                        outerRadius: outer
                    )

                    wedge
                        .fill(wedgeFill(zone))
                        .overlay(
                            wedge.stroke(
                                zone == .sendNow && files.isSending ? Color.accentColor : Color(nsColor: .separatorColor),
                                lineWidth: zone == .sendNow && files.isSending ? 1.5 : 1
                            )
                        )
                        .contentShape(wedge)
                        .onTapGesture { model.activate(zone) }
                        .onDrop(of: [.fileURL, .image], isTargeted: hoverBinding(zone)) { providers in
                            acceptDrop(providers, zone: zone)
                        }
                        .accessibilityLabel(Text(zone.title))

                    if zone == .sendNow, files.isSending {
                        sendProgress(start: start, end: end, inner: inner - 3, outer: outer + 3)
                    }

                    LinkRingZoneLabel(
                        zone: zone,
                        stagedCount: model.stagedFiles.count,
                        notificationCount: notifications.badgeCount,
                        showsSpinner: zone == .sendNow && files.isSending && files.sendFraction == nil
                    )
                    .position(
                        x: geo.size.width / 2 + CGFloat(cos(middle.radians)) * midRadius,
                        y: geo.size.height / 2 + CGFloat(sin(middle.radians)) * midRadius
                    )
                    .allowsHitTesting(false)
                }

                centerDisc(inner: inner)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .overlay(alignment: .bottom) {
            if let failure = model.failure {
                Text(failure)
                    .font(.caption2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.orange.opacity(0.22)))
                    .padding(.bottom, 4)
                    .padding(.horizontal, 36)
            }
        }
    }

    private func centerDisc(inner: CGFloat) -> some View {
        VStack(spacing: 4) {
            Image(systemName: "link")
                .font(.system(size: 24, weight: .semibold))
            Text("Link Ring")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .frame(width: inner * 2 - 14, height: inner * 2 - 14)
        .background(Circle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.96)))
        .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
        .allowsHitTesting(false)
    }

    private func wedgeFill(_ zone: LinkRingZone) -> Color {
        if zone == .sendNow, files.isSending {
            return Color.accentColor.opacity(0.34)
        }
        if model.hoveredZones.contains(zone) {
            return Color.accentColor.opacity(0.32)
        }
        if isActive(zone) {
            return Color.accentColor.opacity(0.22)
        }
        return Color(nsColor: .controlBackgroundColor).opacity(0.96)
    }

    private func isActive(_ zone: LinkRingZone) -> Bool {
        switch zone {
        case .sendNow: false
        case .collectTray: model.detail == .collectionTray
        case .favorites: model.detail == .favorites
        case .notifications: model.detail == .notifications
        case .quickActions: model.detail == .quickActions
        }
    }

    @ViewBuilder
    private func sendProgress(start: Angle, end: Angle, inner: CGFloat, outer: CGFloat) -> some View {
        let fraction = min(max(files.sendFraction ?? 0, 0), 1)
        if fraction > 0 {
            let sweep = end.degrees - start.degrees
            let progressEnd = Angle.degrees(start.degrees + sweep * fraction)
            LinkRingWedge(
                startAngle: start,
                endAngle: progressEnd,
                innerRadius: inner,
                outerRadius: outer
            )
            .fill(Color.accentColor)
            .allowsHitTesting(false)
        }
    }

    private func hoverBinding(_ zone: LinkRingZone) -> Binding<Bool> {
        Binding(
            get: { model.hoveredZones.contains(zone) },
            set: { model.setDragHovering(zone, $0) }
        )
    }

    private func acceptDrop(_ providers: [NSItemProvider], zone: LinkRingZone) -> Bool {
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            let urls = await LinkRingDropLoader.load(providers, model: model)
            guard !urls.isEmpty else { return }
            model.handleDrop(urls, to: zone)
        }
        return true
    }

    // MARK: - Detail card

    private func detailCard(_ detail: LinkRingDetail) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(detailTitle(detail), systemImage: detailSymbol(detail))
                    .font(.headline)
                Spacer()
                Button {
                    model.toggleDetail(detail)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Close"))
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)
            Divider()
            Group {
                switch detail {
                case .collectionTray:
                    CollectionTrayPopover()
                case .favorites:
                    LinkRingFavoritesCard()
                case .notifications:
                    LinkRingNotificationsCard()
                case .quickActions:
                    LinkRingQuickActionsCard()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let failure = model.failure {
                failureBar(failure)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        )
        .padding(.vertical, 10)
        .padding(.trailing, 8)
        .padding(.leading, 4)
    }

    private func detailTitle(_ detail: LinkRingDetail) -> String {
        switch detail {
        case .collectionTray: String(localized: "Collect Tray")
        case .favorites: String(localized: "Clipboard Favorites")
        case .notifications: String(localized: "Notifications")
        case .quickActions: String(localized: "Quick Actions")
        }
    }

    private func detailSymbol(_ detail: LinkRingDetail) -> String {
        switch detail {
        case .collectionTray: "tray.and.arrow.down"
        case .favorites: "pin"
        case .notifications: "bell"
        case .quickActions: "bolt"
        }
    }

    private func failureBar(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("Dismiss") {
                model.clearFailure()
            }
            .buttonStyle(.link)
            .font(.caption)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    // MARK: - Keyboard

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated {
                guard event.window is LinkRingPanel else { return false }
                guard Int(event.keyCode) == kVK_Escape else { return false }
                _ = model.requestDismiss(.escape)
                return true
            }
            return handled ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }
}

/// One wedge of the ring.
private struct LinkRingWedge: Shape {
    let startAngle: Angle
    let endAngle: Angle
    let innerRadius: CGFloat
    let outerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.addArc(
            center: center,
            radius: outerRadius,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: false
        )
        path.addArc(
            center: center,
            radius: innerRadius,
            startAngle: endAngle,
            endAngle: startAngle,
            clockwise: true
        )
        path.closeSubpath()
        return path
    }
}

/// A wedge's symbol, title and optional count badge.
private struct LinkRingZoneLabel: View {
    let zone: LinkRingZone
    let stagedCount: Int
    let notificationCount: Int
    let showsSpinner: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 3) {
                if showsSpinner {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: zone.symbol)
                        .font(.system(size: 17, weight: .semibold))
                }
                Text(zone.title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(width: 78)
            if let count = badgeCount {
                Text("\(count)")
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor))
                    .offset(x: 8, y: -8)
            }
        }
    }

    private var badgeCount: Int? {
        switch zone {
        case .collectTray: stagedCount > 0 ? stagedCount : nil
        case .notifications: notificationCount > 0 ? notificationCount : nil
        case .sendNow, .favorites, .quickActions: nil
        }
    }
}

// MARK: - Cards

private struct LinkRingFavoritesCard: View {
    @Environment(LinkRingModel.self) private var model

    var body: some View {
        Group {
            if model.favoriteItems.isEmpty {
                LinkRingEmptyState(
                    symbol: "pin",
                    title: String(localized: "No pinned clipboard items."),
                    detail: nil
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(model.favoriteItems, id: \.id) { item in
                            Button {
                                model.copyFavorite(item)
                            } label: {
                                row(item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .onAppear {
            model.refreshFavorites()
        }
    }

    private func row(_ item: ClipboardHistoryItem) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol(item.kind))
                .font(.system(size: 14, weight: .medium))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor.opacity(0.14)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title(item))
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle(item))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "doc.on.doc")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .contentShape(Rectangle())
    }

    private func symbol(_ kind: ClipboardHistoryKind) -> String {
        switch kind {
        case .text: "doc.text"
        case .link: "link"
        case .image: "photo"
        case .file: "doc"
        case .html: "chevron.left.forwardslash.chevron.right"
        }
    }

    private func kindTitle(_ kind: ClipboardHistoryKind) -> String {
        switch kind {
        case .text, .html: String(localized: "Text")
        case .link: String(localized: "Links")
        case .image: String(localized: "Images")
        case .file: String(localized: "Files")
        }
    }

    private func title(_ item: ClipboardHistoryItem) -> String {
        switch item.kind {
        case .text, .html, .link:
            let text = item.textContent ?? item.htmlContent ?? ""
            let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
            return firstLine.isEmpty ? kindTitle(item.kind) : firstLine
        case .image:
            if let path = item.imagePath, !path.isEmpty {
                return URL(fileURLWithPath: path).lastPathComponent
            }
            return kindTitle(item.kind)
        case .file:
            if let path = item.textContent, !path.isEmpty {
                return URL(fileURLWithPath: path).lastPathComponent
            }
            return kindTitle(item.kind)
        }
    }

    private func subtitle(_ item: ClipboardHistoryItem) -> String {
        [item.sourceAppName, kindTitle(item.kind)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

private struct LinkRingNotificationsCard: View {
    @Environment(NotificationsModel.self) private var notifications
    @State private var replies: [String: String] = [:]

    var body: some View {
        Group {
            if notifications.notifications.isEmpty {
                LinkRingEmptyState(
                    symbol: "bell",
                    title: String(localized: "No Notifications"),
                    detail: nil
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(notifications.notifications, id: \.key) { notification in
                            row(notification)
                        }
                    }
                    .padding(10)
                }
            }
        }
    }

    private func row(_ notification: PhoneNotification) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                PhoneAppIcon(packageName: notification.packageName, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(NotificationsModel.appName(of: notification))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if let title = notification.title, !title.isEmpty {
                        Text(title)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                    }
                    let preview = NotificationsModel.preview(of: notification)
                    if !preview.isEmpty {
                        Text(preview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                Button {
                    notifications.dismiss(notification)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Dismiss"))
                .accessibilityLabel("Dismiss")
            }
            if notification.reply != nil {
                HStack(spacing: 6) {
                    TextField(
                        String(localized: "Reply"),
                        text: Binding(
                            get: { replies[notification.key] ?? "" },
                            set: { replies[notification.key] = $0 }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit { sendReply(to: notification) }
                    Button {
                        sendReply(to: notification)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .disabled(!NotificationsModel.canSend(replies[notification.key] ?? ""))
                    .help(String(localized: "Send"))
                    .accessibilityLabel("Send")
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    private func sendReply(to notification: PhoneNotification) {
        let text = replies[notification.key] ?? ""
        guard NotificationsModel.canSend(text) else { return }
        if notifications.sendReply(text, to: notification) {
            replies[notification.key] = ""
        }
    }
}

private struct LinkRingQuickActionsCard: View {
    @Environment(ScreenMirroringModel.self) private var mirroring
    @Environment(ConnectedCameraModel.self) private var camera
    @Environment(EarbudSwitcherModel.self) private var earbuds
    @Environment(MediaControlsModel.self) private var media

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: phoneScreenOn) {
                    Label("Phone Screen", systemImage: "iphone")
                }
                .disabled(!mirroring.isOffered && !phoneScreenActive)
                if let tile = camera.tile {
                    Toggle(isOn: webcamOn) {
                        Label(tile.title, systemImage: tile.symbol)
                    }
                    .disabled(!tile.isEnabled)
                }
                if let tile = earbuds.tile {
                    Toggle(isOn: earbudOn) {
                        Label(tile.title, systemImage: tile.symbol)
                    }
                    .disabled(!tile.isEnabled)
                }
                Button {
                    media.playPause()
                } label: {
                    HStack(spacing: 8) {
                        Label(
                            String(localized: "Play/Pause"),
                            systemImage: media.selected?.playing == true ? "pause.fill" : "play.fill"
                        )
                        Spacer()
                        if let session = media.selected, media.isShown {
                            Text(session.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!media.isShown)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(14)
        }
    }

    private var phoneScreenActive: Bool {
        mirroring.sessions.contains { $0.phoneScreen }
    }

    private var phoneScreenOn: Binding<Bool> {
        Binding(
            get: { phoneScreenActive },
            set: { on in
                if on {
                    guard mirroring.isOffered else { return }
                    NSApp.activate()
                    mirroring.openPhoneScreen()
                } else {
                    for session in mirroring.sessions where session.phoneScreen {
                        mirroring.windowClosed(session.id)
                    }
                }
            }
        )
    }

    private var webcamOn: Binding<Bool> {
        Binding(
            get: { camera.tile?.isOn ?? false },
            set: { _ in camera.toggleCamera() }
        )
    }

    private var earbudOn: Binding<Bool> {
        Binding(
            get: { earbuds.tile?.isOn ?? false },
            set: { _ in earbuds.toggle() }
        )
    }
}

private struct LinkRingEmptyState: View {
    let symbol: String
    let title: String
    let detail: String?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.callout.weight(.medium))
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Drops

@MainActor
private enum LinkRingDropLoader {
    static func load(_ providers: [NSItemProvider], model: LinkRingModel) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            if let url = await fileURL(from: provider) {
                urls.append(url)
                continue
            }
            guard let imageType = imageTypeIdentifier(from: provider) else { continue }
            let item = try? await provider.loadItem(forTypeIdentifier: imageType)
            let data: Data?
            if let bytes = item as? Data {
                data = bytes
            } else if let image = item as? NSImage {
                data = image.tiffRepresentation
            } else if let url = item as? URL, url.isFileURL {
                data = try? Data(contentsOf: url)
            } else {
                data = nil
            }
            if let data, let temporary = model.makeTemporaryImageFile(data: data, suggestedName: provider.suggestedName) {
                urls.append(temporary)
            }
        }
        return urls
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return nil }
        let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier)
        if let url = item as? URL, url.isFileURL {
            return url
        }
        if let data = item as? Data,
           let url = URL(dataRepresentation: data, relativeTo: nil),
           url.isFileURL {
            return url
        }
        return nil
    }

    private static func imageTypeIdentifier(from provider: NSItemProvider) -> String? {
        if let registered = provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .image) == true
        }) {
            return registered
        }
        return provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) ? UTType.image.identifier : nil
    }
}
