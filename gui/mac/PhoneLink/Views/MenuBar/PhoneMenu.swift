import AppKit
import PhoneLinkKit
import SwiftUI

/// The phone's controls, in the main menu's Phone menu, grouped and ordered as in the main window's
/// phone area: Do Not Disturb and the ringer; the hotspot and ring-my-phone; sending files and the
/// phone's screen; then what plays on the phone. Each control shows only what the phone offers, and
/// a separator sets the controls off from the items above when `separatesFirstGroup`.
struct PhoneControlGroups: View {
    let deviceStatus: DeviceStatusModel
    let hotspot: HotspotModel
    let files: FileTransferModel
    let navigator: AppNavigator
    let mirroring: ScreenMirroringModel
    let camera: ConnectedCameraModel
    let earbuds: EarbudSwitcherModel
    let media: MediaControlsModel
    let separatesFirstGroup: Bool

    var body: some View {
        let hasControls = deviceStatus.doNotDisturb != nil
            || deviceStatus.ringer != nil
            || hotspot.item != nil
            || deviceStatus.ringMyPhone != nil
            || files.canSend
            || mirroring.isOffered
            || camera.tile != nil
            || earbuds.tile != nil

        if hasControls {
            if separatesFirstGroup {
                Divider()
            }
            PhoneModeItems(deviceStatus: deviceStatus)
            HotspotItem(hotspot: hotspot)
            RingPhoneItems(deviceStatus: deviceStatus)
            SendFilesItem(files: files, navigator: navigator)
            PhoneScreenItem(mirroring: mirroring)
            WebcamItem(camera: camera)
            EarbudItem(earbuds: earbuds)
        }

        // Media opens with its own separator.
        MediaControlItems(media: media)
    }

    /// Any group shows.
    var showsAnything: Bool {
        deviceStatus.doNotDisturb != nil || deviceStatus.ringer != nil || hotspot.item != nil
            || deviceStatus.ringMyPhone != nil || files.canSend || mirroring.isOffered || camera.tile != nil
            || earbuds.tile != nil || (media.isShown && media.selected != nil)
    }
}

/// The phone's Do Not Disturb and ringer controls; nothing while the phone offers neither.
private struct PhoneModeItems: View {
    let deviceStatus: DeviceStatusModel

    var body: some View {
        if let dnd = deviceStatus.doNotDisturb {
            if let isOn = dnd.isOn {
                Toggle(isOn: Binding(get: { isOn }, set: { _ in deviceStatus.toggleDoNotDisturb() })) {
                    Label(dnd.title, systemImage: "moon")
                }
                .disabled(!dnd.isEnabled)
            } else {
                Label(dnd.title, systemImage: "moon")
            }
        }
        if let ringer = deviceStatus.ringer {
            Button {
                deviceStatus.cycleRingerMode()
            } label: {
                Label(ringer.title, systemImage: ringer.symbol)
            }
            .disabled(!ringer.isEnabled)
        }
    }
}

/// Ring the phone to find it, or — while it rings — the seconds left and Stop; nothing while the
/// phone doesn't offer it.
private struct RingPhoneItems: View {
    let deviceStatus: DeviceStatusModel

    var body: some View {
        if let ring = deviceStatus.ringMyPhone {
            if ring.isRinging {
                // A line, not a command: the seconds left.
                Label(ring.title, systemImage: ring.symbol)
                if let stop = ring.stopTitle {
                    Button {
                        deviceStatus.stopRinging()
                    } label: {
                        Label(stop, systemImage: "bell.slash")
                    }
                }
            } else {
                Button {
                    deviceStatus.ringPhone()
                } label: {
                    Label(ring.title, systemImage: ring.symbol)
                }
                .disabled(!ring.isEnabled)
            }
        }
    }
}

/// Open the phone's screen in a window; nothing while mirroring is not offered.
private struct PhoneScreenItem: View {
    let mirroring: ScreenMirroringModel

    var body: some View {
        if mirroring.isOffered {
            Button {
                NSApp.activate()
                mirroring.openPhoneScreen()
            } label: {
                Label("Open Phone Screen", systemImage: "iphone")
            }
        }
    }
}

/// The virtual webcam: opens its control window while the camera is in use, otherwise turns
/// "Use as a camera" on or off; nothing while the phone cannot be a camera.
private struct WebcamItem: View {
    let camera: ConnectedCameraModel

    var body: some View {
        if let tile = camera.tile {
            let title = tile.state.map { "\(tile.title) (\($0))" } ?? tile.title
            Button {
                camera.toggleCamera()
            } label: {
                Label(title, systemImage: tile.symbol)
            }
            .disabled(!tile.isEnabled)
        }
    }
}

/// The primary earbuds: pull them to this Mac or release them back to the phone; nothing until
/// earbuds are chosen in Settings.
private struct EarbudItem: View {
    let earbuds: EarbudSwitcherModel

    var body: some View {
        if let tile = earbuds.tile {
            let title = tile.state.map { "\(tile.title) (\($0))" } ?? tile.title
            Toggle(isOn: Binding(
                get: { tile.isOn },
                set: { _ in earbuds.toggle() }
            )) {
                Label(title, systemImage: tile.symbol)
            }
            .disabled(!tile.isEnabled)
        }
    }
}

/// Send files to the phone (the send window); nothing while the phone is not offered as a target.
private struct SendFilesItem: View {
    let files: FileTransferModel
    let navigator: AppNavigator

    var body: some View {
        if files.canSend {
            Button {
                navigator.showSendFiles()
            } label: {
                Label("Send Files to Phone…", systemImage: "arrow.up.doc")
            }
        }
    }
}

/// Instant hotspot: a toggle, on while this Mac is on the phone's hotspot, that joins it (the first
/// time, pairing with the phone and asking for its consent on the way) or leaves it; nothing while the
/// phone cannot share its connection. macOS's Wi-Fi menu cannot list the phone's hotspot, so it is
/// offered here.
private struct HotspotItem: View {
    let hotspot: HotspotModel

    var body: some View {
        if let item = hotspot.item {
            switch item {
            case .connect, .connected:
                Toggle(isOn: Binding(get: { item == .connected }, set: { _ in hotspot.toggle() })) {
                    Label("Phone Hotspot", systemImage: "personalhotspot")
                }
            case let .working(work):
                Label(work.text, systemImage: "personalhotspot")
            }
        }
    }
}
