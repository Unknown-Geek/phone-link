import PhoneLinkEngine
import PhoneLinkKit
import SwiftUI

private let log = AppLog(category: "settings")

/// Settings › Advanced: this Mac's device-bound registration with the Microsoft account, a reset
/// that re-registers it on the next sign-in, and the app's log.
struct SettingsAdvancedPane: View {
    @Environment(EngineController.self) private var controller
    @Environment(AdbBridgeModel.self) private var adbBridge
    @AppStorage(PreferenceKeys.nanoDirectOnly) private var nanoDirectOnly = false
    @State private var registration: DeviceRegistration?
    @State private var confirmingReset = false
    @State private var resetting = false
    @State private var failure: String?

    var body: some View {
        @Bindable var adbBridge = adbBridge
        Form {
            Section {
                if let registration {
                    LabeledContent("Device ID") {
                        Text(registration.puid).textSelection(.enabled).monospaced()
                    }
                    if registration.distinguishedDeviceIds.isEmpty {
                        LabeledContent("Linked ID", value: String(localized: "Not yet listed"))
                    } else {
                        ForEach(Array(registration.distinguishedDeviceIds.enumerated()), id: \.offset) { _, id in
                            LabeledContent("Linked ID") {
                                Text(id).textSelection(.enabled).monospaced()
                            }
                        }
                    }
                } else {
                    Text("This Mac is not registered yet.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Device Registration")
            } footer: {
                Text(
                    "Phone Link registers this Mac with your Microsoft account as a Windows device so your phone can reach it."
                )
            }

            Section {
                Button("Reset Device Registration…", role: .destructive) { confirmingReset = true }
                    .disabled(!controller.canSignOut || resetting)
            } footer: {
                Text(
                    "Removes this Mac's records from your account and signs out. The next sign-in registers this Mac again with a new ID. The earlier registration stays on your Microsoft account."
                )
            }

            Section {
                Toggle("Direct LAN / Tailscale Only (Disable Microsoft STUN/TURN)", isOn: $nanoDirectOnly)
                    .onChange(of: nanoDirectOnly) { _, enabled in
                        controller.setNanoDirectOnly(enabled)
                    }
            } header: {
                Text("Network")
            } footer: {
                Text("Keeps screen mirroring, audio, and file transfer streams strictly on your local Wi-Fi or Tailscale (E2EE) without contacting Microsoft's STUN/TURN relay servers. Signaling still uses Microsoft's cloud because stock Link to Windows requires it.")
            }

            Section {
                Toggle("Advanced Wireless / Tailscale ADB Bridge", isOn: $adbBridge.enabled)
                if adbBridge.enabled {
                    TextField("Tailscale IP or MagicDNS:port (optional)", text: $adbBridge.remoteTarget)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                    if let validation = adbBridge.targetValidation {
                        if validation.warnsPublicIp {
                            Label("Public IP address detected. Prefer LAN Wi-Fi or Tailscale instead of exposing ADB to the internet.", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else if validation.kind == .invalid {
                            Label("Enter a valid host:port or [IPv6]:port target.", systemImage: "exclamationmark.circle")
                                .font(.caption)
                                .foregroundStyle(.red)
                        } else if validation.skipsMdns {
                            Text("Direct Tailscale target configured; LAN mDNS discovery is skipped.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Stepper(value: $adbBridge.largeFileThresholdMB, in: 10...2048, step: 10) {
                        LabeledContent("Large-file ADB threshold") {
                            Text("\(adbBridge.largeFileThresholdMB) MB")
                                .monospacedDigit()
                        }
                    }

                    Picker("Mirroring Mode", selection: $adbBridge.mirrorMode) {
                        Text("Native Link to Windows").tag(AdbMirrorMode.native)
                        Text("ADB High-Performance (60 fps)").tag(AdbMirrorMode.adb)
                    }
                    if adbBridge.mirrorMode == .adb {
                        Picker("Resolution Cap", selection: $adbBridge.mirrorResolution) {
                            ForEach(AdbMirrorResolution.allCases) { resolution in
                                Text(resolution.title).tag(resolution)
                            }
                        }
                        Stepper(value: $adbBridge.mirrorBitrateMbps, in: 4...24, step: 2) {
                            LabeledContent("Video Bitrate") {
                                Text("\(adbBridge.mirrorBitrateMbps) Mbps")
                                    .monospacedDigit()
                            }
                        }
                        Toggle("Turn phone screen off while mirroring", isOn: $adbBridge.turnScreenOff)
                        Toggle("Keep phone awake while mirroring", isOn: $adbBridge.stayAwake)
                        HStack {
                            TextField("Path to scrcpy-server.jar", text: $adbBridge.scrcpyJarPath)
                                .textFieldStyle(.roundedBorder)
                            Button("Choose…") { chooseScrcpyJar() }
                        }
                        if !adbBridge.scrcpyJarPath.isEmpty, !adbBridge.isJarConfigured {
                            Label("File not found at the selected path.", systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    HStack {
                        LabeledContent("Status", value: adbBridge.healthLabel)
                        Spacer()
                        if adbBridge.state.connected {
                            Button("Disconnect") { Task { await adbBridge.disconnect() } }
                        } else {
                            Button("Connect") { Task { await adbBridge.connect() } }
                        }
                    }
                    if let error = adbBridge.lastError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            } header: {
                Text("Wireless ADB Bridge")
            } footer: {
                Text("Wireless only (LAN Wi-Fi or Tailscale). Disabled by default so stock Link to Windows runs unchanged. No scrcpy binary is bundled; supply your own scrcpy-server JAR for ADB mirroring.")
            }

            SettingsLogSection()
        }
        .settingsPaneForm()
        .task { registration = controller.deviceRegistration() }
        .confirmationDialog(
            "Reset This Mac's Device Registration?",
            isPresented: $confirmingReset,
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) { reset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This Mac will be removed from your account and signed out. Sign in again to reconnect your phone.")
        }
        .alert("Phone Link Couldn't Reset the Registration", isPresented: failurePresented) {
        } message: {
            Text(failure ?? "")
        }
    }

    private var failurePresented: Binding<Bool> {
        Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    }

    private func reset() {
        resetting = true
        Task {
            do {
                try await controller.resetDeviceRegistration()
            } catch {
                log.error("device registration not reset: \(error: error)")
                failure = UserText.describe(error)
            }

            resetting = false
            registration = controller.deviceRegistration()
        }
    }

    private func chooseScrcpyJar() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            adbBridge.scrcpyJarPath = url.path
        }
    }
}
