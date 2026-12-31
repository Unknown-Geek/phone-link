import AppKit
import PhoneLinkKit
import SwiftUI
import UniformTypeIdentifiers

/// The Link Ring's temporary collection tray: the staged files with thumbnails and Remove, plus
/// Send All and Clear. Dropped files stay here until sent or cleared.
struct CollectionTrayPopover: View {
    @Environment(LinkRingModel.self) private var model
    @Environment(FileTransferModel.self) private var files

    var body: some View {
        VStack(spacing: 0) {
            if model.stagedFiles.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(model.stagedFiles, id: \.self) { url in
                            row(url)
                        }
                    }
                    .padding(10)
                }
                Divider()
                footer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 30))
                .foregroundStyle(.tertiary)
            Text("No staged files.")
                .font(.callout.weight(.medium))
            Text("Drop files on the Collect Tray wedge.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        VStack(spacing: 8) {
            HStack {
                Button("Clear") {
                    model.clearStagedFiles()
                }
                .disabled(model.stagedFiles.isEmpty)
                Spacer()
                Button {
                    model.sendAllStaged()
                } label: {
                    Label("Send All", systemImage: "arrow.up.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!files.canSend || model.stagedFiles.isEmpty)
            }
            if let reason = files.sendUnavailableReason {
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
    }

    private func row(_ url: URL) -> some View {
        HStack(spacing: 8) {
            thumbnail(url)
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(url.deletingLastPathComponent().path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Button {
                model.removeStagedFile(url)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Remove"))
            .accessibilityLabel("Remove")
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    @ViewBuilder
    private func thumbnail(_ url: URL) -> some View {
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
        }
    }
}
