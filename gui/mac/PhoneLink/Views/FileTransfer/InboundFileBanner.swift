import AppKit
import PhoneLinkKit
import SwiftUI
import UniformTypeIdentifiers

/// The card near the top-right screen edge for files just received from the phone: an image preview
/// when the file is an image, its name, and Copy, Reveal in Finder and Open. Hovering pauses the
/// card's auto-dismiss.
struct InboundFileBanner: View {
    @Environment(FileTransferModel.self) private var model

    var body: some View {
        if let file = model.inboundFile {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    preview(for: file)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.lastPathComponent)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if model.inboundFiles.count > 1 {
                            Text("\(model.inboundFiles.count) files")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    Button {
                        model.dismissInboundBanner()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Dismiss")
                }

                HStack(spacing: 8) {
                    Button("Copy") { model.copyInboundFile() }
                    Button("Reveal in Finder") { model.revealInboundFile() }
                    Spacer(minLength: 0)
                    Button("Open") { model.openInboundFile() }
                        .keyboardShortcut(.defaultAction)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(14)
            .frame(width: 360)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .onHover { model.setInboundBannerHovered($0) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Files received"))
        }
    }

    @ViewBuilder private func preview(for file: URL) -> some View {
        if let image = Self.imagePreview(for: file) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                .resizable()
                .frame(width: 44, height: 44)
        }
    }

    /// The file's thumbnail when it is an image; `nil` for any other kind of file.
    static func imagePreview(for file: URL) -> NSImage? {
        guard let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image) else {
            return nil
        }
        return NSImage(contentsOf: file)
    }
}
