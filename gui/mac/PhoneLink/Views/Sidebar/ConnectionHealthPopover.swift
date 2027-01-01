import AppKit
import PhoneLinkEngine
import PhoneLinkKit
import SwiftUI
import UniformTypeIdentifiers

/// Live transport diagnostics popover opened from the sidebar phone status line or PhoneMenu.
struct ConnectionHealthPopover: View {
    @Environment(EngineController.self) private var controller
    @Environment(DeviceStatusModel.self) private var deviceStatus
    @Environment(PhoneFilesModel.self) private var phoneFiles
    @Environment(ConnectedCameraModel.self) private var camera
    @Environment(EarbudSwitcherModel.self) private var earbuds
    @Environment(AdbBridgeModel.self) private var adbBridge

    @State private var snapshot: ConnectionHealthSnapshot?
    @State private var repairing = false
    @State private var repairMessage: String?
    @State private var exportError: String?

    var body: some View {
        let current = snapshot ?? controller.connectionHealth()
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Connection Health")
                    .font(.headline)
                Spacer()
                Button {
                    snapshot = controller.connectionHealth()
                    phoneFiles.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh")
                .accessibilityLabel("Refresh")
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                healthRow(
                    title: String(localized: "Link to Windows Relay"),
                    value: relayLabel(current),
                    tint: relayTint(current.relayState)
                )
                healthRow(
                    title: String(localized: "Streaming Path"),
                    value: pathLabel(current.nanoPath),
                    tint: pathTint(current.nanoPath)
                )
                healthRow(
                    title: String(localized: "Bluetooth Link"),
                    value: bluetoothLabel(current),
                    tint: bluetoothTint(current)
                )
                if let phoneStatus = deviceStatus.status, phoneStatus.live {
                    if phoneStatus.bluetooth != .unknown {
                        healthRow(
                            title: String(localized: "Phone Bluetooth"),
                            value: phoneStatus.bluetooth == .on ? String(localized: "On") : String(localized: "Off"),
                            tint: phoneStatus.bluetooth == .on ? .green : .secondary
                        )
                    }
                    if let mobileData = phoneStatus.mobileData {
                        healthRow(
                            title: String(localized: "Mobile Data"),
                            value: mobileData ? String(localized: "On") : String(localized: "Off"),
                            tint: mobileData ? .green : .secondary
                        )
                    }
                }
                healthRow(
                    title: String(localized: "Finder Integration"),
                    value: fileProviderLabel,
                    tint: fileProviderTint
                )
                healthRow(
                    title: String(localized: "Virtual Webcam"),
                    value: cameraExtensionLabel,
                    tint: cameraExtensionTint
                )
                healthRow(
                    title: String(localized: "ADB Bridge"),
                    value: adbBridge.healthLabel,
                    tint: adbBridge.state.connected ? .green : .secondary
                )
            }

            if let repairMessage {
                Text(repairMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let exportError {
                Text(exportError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Button {
                    Task { await repair() }
                } label: {
                    if repairing {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Repair Connection")
                    }
                }
                .disabled(repairing)

                Spacer()

                Button("Export Redacted Logs…") {
                    Task { await exportLogs() }
                }
            }
        }
        .padding(14)
        .frame(width: 320)
        .onAppear {
            snapshot = controller.connectionHealth()
        }
    }

    private func healthRow(title: String, value: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.trailing)
        }
    }

    private func relayLabel(_ snap: ConnectionHealthSnapshot) -> String {
        switch snap.relayState {
        case .connected:
            if let ms = snap.lastSignalrPingMs {
                return String(localized: "Connected (\(ms) ms)")
            }
            return String(localized: "Connected")
        case .reconnecting:
            if snap.reconnectAttempts > 0 {
                return String(localized: "Reconnecting (\(snap.reconnectAttempts))")
            }
            return String(localized: "Reconnecting")
        case .disconnected:
            return String(localized: "Disconnected")
        }
    }

    private func relayTint(_ state: RelayConnectionState) -> Color {
        switch state {
        case .connected: .green
        case .reconnecting: .orange
        case .disconnected: .red
        }
    }

    private func pathLabel(_ kind: NanoPathKind) -> String {
        switch kind {
        case .idle: String(localized: "Idle")
        case .directLan: String(localized: "Direct Wi-Fi")
        case .directTailscale: String(localized: "Tailscale")
        case .cloudRelay: String(localized: "Cloud Relay")
        case .otherDirect: String(localized: "Direct")
        }
    }

    private func pathTint(_ kind: NanoPathKind) -> Color {
        switch kind {
        case .directLan, .directTailscale, .otherDirect: .green
        case .cloudRelay: .orange
        case .idle: .secondary
        }
    }

    private func bluetoothLabel(_ snap: ConnectionHealthSnapshot) -> String {
        if let primary = earbuds.primaryDevice {
            return primary.isConnected ? String(localized: "Connected") : String(localized: "Disconnected")
        }
        guard let connected = snap.bluetoothConnected else {
            return earbuds.bluetoothOn ? String(localized: "Ready") : String(localized: "Off")
        }
        return connected ? String(localized: "Connected") : String(localized: "Disconnected")
    }

    private func bluetoothTint(_ snap: ConnectionHealthSnapshot) -> Color {
        if let primary = earbuds.primaryDevice {
            return primary.isConnected ? .green : .secondary
        }
        if let connected = snap.bluetoothConnected {
            return connected ? .green : .secondary
        }
        return earbuds.bluetoothOn ? .green : .secondary
    }

    private var fileProviderLabel: String {
        if !phoneFiles.available {
            return String(localized: "Unavailable")
        }
        if !phoneFiles.enabled {
            return String(localized: "Off")
        }
        if phoneFiles.needsPermission {
            return String(localized: "Permission Needed")
        }
        return phoneFiles.state?.running == true ? String(localized: "Registered") : String(localized: "Not Registered")
    }

    private var fileProviderTint: Color {
        guard phoneFiles.available, phoneFiles.enabled else { return .secondary }
        if phoneFiles.needsPermission { return .orange }
        return phoneFiles.state?.running == true ? .green : .orange
    }

    private var cameraExtensionLabel: String {
        switch camera.extensionState {
        case .active: String(localized: "Activated")
        case .activating: String(localized: "Activating…")
        case .needsApproval: String(localized: "Approval Needed")
        case .needsRestart: String(localized: "Restart Required")
        case .notRequested: String(localized: "Not Activated")
        case .failed: String(localized: "Error")
        }
    }

    private var cameraExtensionTint: Color {
        switch camera.extensionState {
        case .active: .green
        case .activating, .needsApproval, .needsRestart: .orange
        case .notRequested: .secondary
        case .failed: .red
        }
    }

    private func repair() async {
        repairing = true
        repairMessage = nil
        let error = await controller.repairSession()
        phoneFiles.recheckIntegration()
        snapshot = controller.connectionHealth()
        repairing = false
        repairMessage = error ?? String(localized: "Session repair requested.")
    }

    private func exportLogs() async {
        exportError = nil
        let panel = NSSavePanel()
        panel.nameFieldStringValue = LogArchive.suggestedFileName(at: Date())
        panel.allowedContentTypes = [.log, .plainText]
        let response = await panel.begin()
        guard response == .OK, let destination = panel.url else { return }
        do {
            try await LogArchive.save(to: destination)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            exportError = UserText.describe(error)
        }
    }
}
