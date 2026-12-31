import AppKit
import Carbon.HIToolbox
import PhoneLinkKit
import SwiftUI

/// The clipboard shelf's content: search and filter at the top, the history cards below, and
/// keyboard navigation while the panel is key.
struct ClipboardShelfView: View {
    @Environment(ClipboardShelfModel.self) private var model
    let onDismiss: () -> Void

    @FocusState private var searchFocused: Bool
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            if let failure = model.failure {
                failureBar(failure)
            }
        }
        .frame(minWidth: 580, minHeight: 420)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            searchFocused = true
            installKeyMonitor()
        }
        .onDisappear {
            removeKeyMonitor()
        }
        .onChange(of: model.focusRequest) { _, _ in
            searchFocused = true
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(
                    "Search clipboard history",
                    text: Binding(
                        get: { model.query },
                        set: { model.setQuery($0) }
                    )
                )
                .textFieldStyle(.plain)
                .focused($searchFocused)
                if !model.query.isEmpty {
                    Button {
                        model.setQuery("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(String(localized: "Clear Search"))
                }
            }
            HStack(spacing: 10) {
                Picker(
                    "Filter",
                    selection: Binding(
                        get: { model.filter },
                        set: { model.setFilter($0) }
                    )
                ) {
                    ForEach(ClipboardShelfFilter.allCases) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Button("Clear Unpinned") {
                    model.clearUnpinned()
                }
                .disabled(!model.items.contains { !$0.isPinned })
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var content: some View {
        if !model.isAvailable {
            emptyState(String(localized: "Clipboard history is available once Phone Link is connected."))
        } else if model.items.isEmpty {
            emptyState(
                model.query.isEmpty && model.filter == .all
                    ? String(localized: "No clipboard items yet.")
                    : String(localized: "No items match your search.")
            )
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.items, id: \.id) { item in
                            ClipboardCardView(
                                item: item,
                                isSelected: model.selectionID == item.id,
                                onSelect: { model.select(item.id) },
                                onTogglePin: { model.togglePin(item) },
                                onDelete: { model.delete(item) }
                            )
                            .id(item.id)
                            .onAppear {
                                model.loadMoreIfNeeded(current: item)
                            }
                        }
                        if model.isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .padding(.vertical, 8)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: model.selectionID) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }

    private func emptyState(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "clipboard")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }

    private func failureBar(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button("Dismiss") {
                model.clearFailure()
            }
            .buttonStyle(.link)
            .font(.caption)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    // MARK: - Keyboard

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated {
                guard event.window is ClipboardShelfPanel else { return false }
                return handleKey(event)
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

    /// Handles a key the shelf uses; returns whether the event was consumed.
    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function])

        switch Int(event.keyCode) {
        case kVK_UpArrow where modifiers.isEmpty:
            model.selectPrevious()
            return true
        case kVK_DownArrow where modifiers.isEmpty:
            model.selectNext()
            return true
        case kVK_Return where modifiers.isEmpty, kVK_ANSI_KeypadEnter where modifiers.isEmpty:
            if model.copySelected() {
                onDismiss()
            }
            return true
        case kVK_Escape where modifiers.isEmpty:
            onDismiss()
            return true
        case kVK_ANSI_P where modifiers == .command:
            _ = model.togglePinSelected()
            return true
        case kVK_Delete where modifiers == .command:
            model.deleteSelected()
            return true
        default:
            return false
        }
    }
}
