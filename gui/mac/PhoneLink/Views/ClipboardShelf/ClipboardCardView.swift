import AppKit
import PhoneLinkEngine
import PhoneLinkKit
import SwiftUI
import UniformTypeIdentifiers

private let cardLog = AppLog(category: "clipboard")

/// One clipboard history card: text, link, image or file content with its source, timestamp and
/// actions. The card's kind decides its content; clicking anywhere selects it.
struct ClipboardCardView: View {
    let item: ClipboardHistoryItem
    let isSelected: Bool
    let onSelect: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            sourceIcon
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 6) {
                content
                footer
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : Color(nsColor: .separatorColor),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private var content: some View {
        switch item.kind {
        case .text, .html:
            Text(item.textContent ?? item.htmlContent ?? "")
                .font(.body)
                .lineLimit(4)
                .textSelection(.disabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .link:
            linkContent
        case .image:
            imageContent
        case .file:
            fileContent
        }
    }

    private var linkContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let host = linkHost {
                Text(host)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.16)))
            }
            Text(item.textContent ?? "")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open in Browser") {
                guard let url = linkURL else { return }
                if !NSWorkspace.shared.open(url) {
                    cardLog.error("link could not be opened in the browser")
                }
            }
            .buttonStyle(.link)
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var imageContent: some View {
        ClipboardImageContent(item: item)
            .onDrag { cardDragProvider }
    }

    @ViewBuilder
    private var fileContent: some View {
        if let url = fileURL {
            HStack(spacing: 6) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 18, height: 18)
                Text(url.lastPathComponent)
                    .font(.body)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onDrag { cardDragProvider }
        } else {
            Text(item.textContent ?? "")
                .font(.body)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
            }
            Text(metadata)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            Button(action: onTogglePin) {
                Image(systemName: item.isPinned ? "pin.fill" : "pin")
            }
            .buttonStyle(.borderless)
            .help(item.isPinned ? String(localized: "Unpin") : String(localized: "Pin"))
            .opacity(hovering || isSelected || item.isPinned ? 1 : 0)
            Button(action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help(String(localized: "Delete"))
            .opacity(hovering || isSelected ? 1 : 0)
        }
        .font(.caption)
    }

    @ViewBuilder
    private var sourceIcon: some View {
        if let bundleID = item.sourceAppBundleId,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: item.origin == .phone ? "iphone" : "clipboard")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }

    private var linkURL: URL? {
        guard let text = item.textContent else { return nil }
        return URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var linkHost: String? {
        guard let host = linkURL?.host, !host.isEmpty else { return nil }
        return host
    }

    private var fileURL: URL? {
        guard let text = item.textContent,
              let data = text.data(using: .utf8),
              let paths = try? JSONDecoder().decode([String].self, from: data),
              let first = paths.first
        else {
            return nil
        }
        return URL(fileURLWithPath: first)
    }

    private var metadata: String {
        var parts: [String] = []
        switch item.kind {
        case .text, .html:
            let text = item.textContent ?? item.htmlContent ?? ""
            parts.append(String(localized: "\(text.count) characters"))
        case .link, .image, .file:
            break
        }
        let timestamp = Date(timeIntervalSince1970: Double(item.createdAtMs) / 1000)
        parts.append(timestamp.formatted(.relative(presentation: .named)))
        if let name = item.sourceAppName, !name.isEmpty {
            parts.append(name)
        } else if item.origin == .phone {
            parts.append(String(localized: "Phone"))
        }
        return parts.joined(separator: " · ")
    }

    private var cardDragProvider: NSItemProvider {
        switch item.kind {
        case .image:
            if let path = item.imagePath, let provider = NSItemProvider(contentsOf: URL(fileURLWithPath: path)) {
                return provider
            }
        case .file:
            if let url = fileURL, let provider = NSItemProvider(contentsOf: url) {
                return provider
            }
        default:
            break
        }
        return NSItemProvider()
    }
}

/// A stored image's aspect-fit preview, pixel dimensions and Save to Disk action.
private struct ClipboardImageContent: View {
    let item: ClipboardHistoryItem
    @State private var image: NSImage?
    @State private var dimensions: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 220, maxHeight: 110, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.2))
                    .frame(width: 140, height: 72)
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    }
            }
            HStack(spacing: 8) {
                if let dimensions {
                    Text(dimensions)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Save to Disk…") { saveImage() }
                    .buttonStyle(.link)
                    .font(.caption)
                    .disabled(item.imagePath == nil)
            }
        }
        .task(id: item.imagePath) {
            guard let path = item.imagePath else {
                image = nil
                dimensions = nil
                return
            }
            let loaded = NSImage(contentsOfFile: path)
            image = loaded
            dimensions = loaded.flatMap(Self.dimensions(of:))
        }
    }

    private func saveImage() {
        guard let path = item.imagePath else { return }
        let source = URL(fileURLWithPath: path)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "clipboard-\(item.id).png"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            cardLog.error("clipboard image not saved: \(error: error)")
            let alert = NSAlert()
            alert.messageText = String(localized: "Couldn't Save Image")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: String(localized: "OK"))
            alert.runModal()
        }
    }

    private static func dimensions(of image: NSImage) -> String? {
        guard let rep = image.representations.max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }),
              rep.pixelsWide > 0, rep.pixelsHigh > 0
        else {
            return nil
        }
        return "\(rep.pixelsWide) × \(rep.pixelsHigh)"
    }
}
