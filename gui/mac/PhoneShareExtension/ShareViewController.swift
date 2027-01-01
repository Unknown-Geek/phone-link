import AppKit
import os
import UniformTypeIdentifiers

private let log = Logger(
    subsystem: "\(PhoneLinkIdentity.bundleID).PhoneShareExtension",
    category: "share"
)

/// Finder's Share ▸ Send to Phone: stages shared files, images and text in the shared App Group
/// queue, asks the app to drain it, and starts the app when it is not running. The extension links
/// no engine code.
final class ShareViewController: NSViewController {
    private let progress = NSProgressIndicator()
    private var started = false

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 72))
        progress.style = .spinning
        progress.controlSize = .regular
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.startAnimation(nil)
        root.addSubview(progress)
        NSLayoutConstraint.activate([
            progress.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            progress.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        startIfNeeded()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        startIfNeeded()
    }

    private func startIfNeeded() {
        guard !started, extensionContext != nil else { return }
        started = true
        Task { @MainActor in
            await stageSharedItems()
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        }
    }

    @MainActor
    private func stageSharedItems() async {
        guard let queue = PhoneShareQueue.defaultQueue() else {
            log.error("share queue unavailable; no App Group container")
            return
        }
        queue.removeStale()

        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            .flatMap { $0.attachments ?? [] }
        guard !providers.isEmpty else { return }

        let staging: URL
        do {
            staging = try queue.makeStagingDirectory()
        } catch {
            log.error("share staging directory not made: \(String(describing: error), privacy: .public)")
            return
        }

        var staged = 0
        for provider in providers {
            guard staged < PhoneShareQueue.maxItems else { break }
            if await stage(provider, queue: queue, in: staging) {
                staged += 1
            }
        }

        guard staged > 0 else {
            queue.discardStagingDirectory(staging)
            return
        }

        do {
            try queue.commit(staging)
        } catch {
            log.error("share batch not committed: \(String(describing: error), privacy: .public)")
            queue.discardStagingDirectory(staging)
            return
        }

        DistributedNotificationCenter.default().postNotificationName(
            PhoneShareQueue.didEnqueueNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        launchHostIfNeeded()
    }

    // MARK: - Staging

    @MainActor
    private func stage(_ provider: NSItemProvider, queue: PhoneShareQueue, in staging: URL) async -> Bool {
        if let url = await fileURL(from: provider) {
            return copy(url, queue: queue, staging: staging, named: provider.suggestedName)
        }

        if let type = imageTypeIdentifier(from: provider), let item = await loadItem(type, from: provider) {
            if let url = item as? URL, url.isFileURL {
                return copy(url, queue: queue, staging: staging, named: provider.suggestedName)
            }
            if let payload = imagePayload(from: item, typeIdentifier: type) {
                let name = stagedName(
                    provider.suggestedName,
                    fallback: "Image",
                    fileExtension: payload.fileExtension,
                    replacingExtension: true
                )
                return (try? queue.writeFile(data: payload.data, to: staging, named: name)) != nil
            }
        }

        if let type = textTypeIdentifier(from: provider), let item = await loadItem(type, from: provider) {
            if let url = item as? URL, url.isFileURL {
                return copy(url, queue: queue, staging: staging, named: provider.suggestedName)
            }
            let text: String? = switch item {
            case let string as String: string
            case let attributed as NSAttributedString: attributed.string
            case let data as Data: String(data: data, encoding: .utf8)
            default: nil
            }
            if let text, let data = text.data(using: .utf8) {
                let name = stagedName(provider.suggestedName, fallback: "Text", fileExtension: "txt")
                return (try? queue.writeFile(data: data, to: staging, named: name)) != nil
            }
        }
        return false
    }

    @MainActor
    private func copy(_ source: URL, queue: PhoneShareQueue, staging: URL, named preferredName: String?) -> Bool {
        let scoped = source.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                source.stopAccessingSecurityScopedResource()
            }
        }
        do {
            try queue.copyFile(from: source, to: staging, named: preferredName ?? source.lastPathComponent)
            return true
        } catch PhoneShareQueueError.notAFile {
            log.debug("shared item skipped; not a regular file")
            return false
        } catch {
            log.error("shared file not staged: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    private func imagePayload(from item: NSSecureCoding, typeIdentifier: String) -> (data: Data, fileExtension: String)? {
        if let data = item as? Data {
            return (data, UTType(typeIdentifier)?.preferredFilenameExtension ?? "png")
        }
        if let image = item as? NSImage, let tiff = image.tiffRepresentation {
            if let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                return (png, "png")
            }
            return (tiff, "tiff")
        }
        return nil
    }

    private func stagedName(
        _ suggested: String?,
        fallback: String,
        fileExtension suffix: String,
        replacingExtension: Bool = false
    ) -> String {
        let base = suggested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stem = base.isEmpty ? fallback : (base as NSString).deletingPathExtension
        let existing = base.isEmpty ? "" : (base as NSString).pathExtension
        let extensionName = replacingExtension || existing.isEmpty ? suffix : existing
        return extensionName.isEmpty ? stem : "\(stem).\(extensionName)"
    }

    @MainActor
    private func loadItem(_ typeIdentifier: String, from provider: NSItemProvider) async -> NSSecureCoding? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, error in
                if let error {
                    log.debug("shared item not loaded: \(String(describing: error), privacy: .public)")
                }
                continuation.resume(returning: item)
            }
        }
    }

    @MainActor
    private func fileURL(from provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return nil }
        guard let item = await loadItem(UTType.fileURL.identifier, from: provider) else { return nil }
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

    private func imageTypeIdentifier(from provider: NSItemProvider) -> String? {
        let registered = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
        if let registered {
            return registered
        }
        return provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) ? UTType.image.identifier : nil
    }

    private func textTypeIdentifier(from provider: NSItemProvider) -> String? {
        for type in [UTType.utf8PlainText.identifier, UTType.plainText.identifier, UTType.text.identifier]
        where provider.hasItemConformingToTypeIdentifier(type) {
            return type
        }
        return nil
    }

    // MARK: - Host

    private func launchHostIfNeeded() {
        let bundleID = PhoneLinkIdentity.bundleID
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { return }
        guard let appURL = hostApplicationURL() else {
            log.error("host application not found to drain the share queue")
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = [PhoneShareQueue.launchArgument]
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
            if let error {
                log.error("host application not launched: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func hostApplicationURL() -> URL? {
        var url = Bundle.main.bundleURL
        while url.pathExtension != "app" && url.path != "/" {
            url.deleteLastPathComponent()
        }
        if url.pathExtension == "app" {
            return url
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: PhoneLinkIdentity.bundleID)
    }
}
