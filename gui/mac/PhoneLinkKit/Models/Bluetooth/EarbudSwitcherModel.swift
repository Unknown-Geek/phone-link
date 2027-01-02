import Foundation
import Observation

/// The chosen earbuds or headset: pulling it to this Mac connects it over Bluetooth, and releasing
/// it disconnects it so the phone can take it back. One paired audio device is designated in
/// Settings›General and remembered by its Bluetooth address.
@MainActor
@Observable
public final class EarbudSwitcherModel {
    /// Paired Bluetooth audio devices as last read.
    public private(set) var devices: [BluetoothAudioDevice] = []
    /// Whether this Mac's Bluetooth radio is on.
    public private(set) var bluetoothOn = false
    /// A connection or disconnection is under way.
    public private(set) var isBusy = false
    /// The designated device's Bluetooth address, when one is chosen.
    public private(set) var primaryAddress: String?

    /// Reports a failure to the user (set by the app).
    @ObservationIgnored public var presentFailure: (SettingsFailure) -> Void = { _ in }

    @ObservationIgnored private let switcher: any BluetoothEarbudSwitching
    @ObservationIgnored private let defaults: UserDefaults

    public init(switcher: any BluetoothEarbudSwitching, defaults: UserDefaults = .standard) {
        self.switcher = switcher
        self.defaults = defaults
        primaryAddress = defaults.string(forKey: PreferenceKeys.primaryEarbudAddress)
        refresh()
    }

    /// The designated device when it is still paired.
    public var primaryDevice: BluetoothAudioDevice? {
        guard let primaryAddress else { return nil }
        return devices.first { $0.address == primaryAddress }
    }

    /// Re-reads the radio and the paired audio devices.
    public func refresh() {
        bluetoothOn = switcher.isBluetoothOn()
        devices = switcher.pairedAudioDevices()
    }

    /// Designates the primary device, or clears the choice with `nil`.
    public func setPrimary(_ address: String?) {
        let address = address?.isEmpty == true ? nil : address
        primaryAddress = address
        if let address {
            defaults.set(address, forKey: PreferenceKeys.primaryEarbudAddress)
        } else {
            defaults.removeObject(forKey: PreferenceKeys.primaryEarbudAddress)
        }
    }

    /// The Earbuds tile; `nil` until the user chooses earbuds in Settings.
    public var tile: PhoneControlTile? {
        guard primaryAddress != nil else { return nil }
        let trimmed = primaryDevice?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (trimmed?.isEmpty == false ? trimmed : nil) ?? String(localized: "Earbuds")
        let symbol = "headphones"
        guard bluetoothOn else {
            return PhoneControlTile(.earbuds, title, state: String(localized: "Bluetooth Off"), symbol: symbol, isEnabled: false)
        }
        guard let device = primaryDevice else {
            return PhoneControlTile(.earbuds, title, state: String(localized: "Not Available"), symbol: symbol, isEnabled: false)
        }
        if isBusy {
            return PhoneControlTile(.earbuds, title, state: String(localized: "Switching…"), symbol: symbol, isBusy: true, isEnabled: false)
        }

        let connected = device.isConnected
        return PhoneControlTile(
            .earbuds,
            title,
            state: connected ? String(localized: "Connected") : String(localized: "Off", comment: "Control state"),
            symbol: symbol,
            isOn: connected,
            isEnabled: true
        )
    }

    /// Pulls the chosen earbuds to this Mac or releases them back to the phone.
    public func toggle() {
        guard !isBusy else { return }
        refresh()
        guard bluetoothOn else {
            fail(String(localized: "Turn on Bluetooth on this Mac and try again."))
            return
        }
        guard let address = primaryAddress else {
            fail(String(localized: "Choose earbuds in Settings."))
            return
        }
        guard let device = primaryDevice else {
            fail(String(localized: "This Mac no longer has that earbud paired."))
            return
        }

        if device.isConnected {
            isBusy = true
            let result = switcher.disconnect(address: address)
            isBusy = false
            switch result {
            case .success:
                setConnected(false, at: address)
            case .failure:
                fail(String(localized: "The earbuds didn't respond. Try again."))
            }
            return
        }

        isBusy = true
        switcher.connect(address: address) { [weak self] result in
            guard let self else { return }
            self.isBusy = false
            switch result {
            case .success:
                self.setConnected(true, at: address)
            case .failure:
                self.fail(String(localized: "The earbuds didn't respond. Try again."))
            }
        }
    }

    private func setConnected(_ connected: Bool, at address: String) {
        guard let index = devices.firstIndex(where: { $0.address == address }) else { return }
        let device = devices[index]
        devices[index] = BluetoothAudioDevice(address: device.address, name: device.name, isConnected: connected)
    }

    private func fail(_ message: String) {
        presentFailure(SettingsFailure(title: String(localized: "Couldn't Switch Earbuds"), message: message))
    }
}
