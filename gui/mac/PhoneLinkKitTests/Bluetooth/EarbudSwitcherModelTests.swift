import Foundation
import Testing
@testable import PhoneLinkKit

@MainActor
struct EarbudSwitcherModelTests {
    private let defaults = InMemoryDefaults()
    private let switcher = FakeBluetoothSwitcher()
    private let airpods = BluetoothAudioDevice(address: "AA:BB:CC:DD:EE:01", name: "AirPods", isConnected: true)
    private let sony = BluetoothAudioDevice(address: "AA:BB:CC:DD:EE:02", name: "Sony WH-1000XM5", isConnected: false)

    private func makeModel() -> EarbudSwitcherModel {
        EarbudSwitcherModel(switcher: switcher, defaults: defaults)
    }

    // MARK: - Loading and the primary choice

    @Test func pairedAudioDevicesAndPrimaryAddressLoadAtStart() {
        switcher.devices = [airpods, sony]
        defaults.set(airpods.address, forKey: PreferenceKeys.primaryEarbudAddress)

        let model = makeModel()

        #expect(model.bluetoothOn)
        #expect(model.devices == [airpods, sony])
        #expect(model.primaryAddress == airpods.address)
        #expect(model.primaryDevice == airpods)
    }

    @Test func choosingAndClearingPrimaryIsPersisted() {
        switcher.devices = [airpods, sony]
        let model = makeModel()
        #expect(model.primaryAddress == nil)

        model.setPrimary(sony.address)
        #expect(model.primaryAddress == sony.address)
        #expect(defaults.string(forKey: PreferenceKeys.primaryEarbudAddress) == sony.address)
        #expect(model.primaryDevice == sony)

        model.setPrimary("")
        #expect(model.primaryAddress == nil)
        #expect(defaults.string(forKey: PreferenceKeys.primaryEarbudAddress) == nil)

        model.setPrimary(airpods.address)
        model.setPrimary(nil)
        #expect(model.primaryAddress == nil)
        #expect(defaults.object(forKey: PreferenceKeys.primaryEarbudAddress) == nil)
    }

    // MARK: - The tile

    @Test func tileIsHiddenUntilEarbudsAreChosen() {
        switcher.devices = [airpods, sony]
        let model = makeModel()
        #expect(model.tile == nil)

        model.setPrimary(airpods.address)
        #expect(model.tile == PhoneControlTile(.earbuds, "AirPods", state: "Connected", symbol: "headphones", isOn: true))
    }

    @Test func tileReflectsConnectionBluetoothAndBusyStates() {
        switcher.devices = [airpods, sony]
        defaults.set(sony.address, forKey: PreferenceKeys.primaryEarbudAddress)
        let model = makeModel()
        #expect(model.tile == PhoneControlTile(.earbuds, "Sony WH-1000XM5", state: "Off", symbol: "headphones"))

        switcher.bluetoothOn = false
        model.refresh()
        #expect(model.tile == PhoneControlTile(.earbuds, "Sony WH-1000XM5", state: "Bluetooth Off", symbol: "headphones", isEnabled: false))

        switcher.bluetoothOn = true
        model.refresh()
        switcher.holdsConnect = true
        model.toggle()
        #expect(model.isBusy)
        #expect(model.tile == PhoneControlTile(.earbuds, "Sony WH-1000XM5", state: "Switching…", symbol: "headphones", isBusy: true, isEnabled: false))

        switcher.finishConnect(.success(()))
        #expect(!model.isBusy)
        #expect(model.tile == PhoneControlTile(.earbuds, "Sony WH-1000XM5", state: "Connected", symbol: "headphones", isOn: true))
    }

    @Test func tileIsDisabledWhileTheChosenEarbudsAreNoLongerPaired() {
        defaults.set(airpods.address, forKey: PreferenceKeys.primaryEarbudAddress)
        switcher.devices = [sony]

        let model = makeModel()

        #expect(model.primaryDevice == nil)
        #expect(model.tile == PhoneControlTile(.earbuds, "Earbuds", state: "Not Available", symbol: "headphones", isEnabled: false))
    }

    // MARK: - Toggling

    @Test func togglingWhileBluetoothIsOffReportsFailureWithoutCrashing() {
        switcher.bluetoothOn = false
        defaults.set(airpods.address, forKey: PreferenceKeys.primaryEarbudAddress)
        let model = makeModel()
        var failures: [SettingsFailure] = []
        model.presentFailure = { failures.append($0) }

        model.toggle()

        #expect(switcher.connectAddresses.isEmpty)
        #expect(switcher.disconnectAddresses.isEmpty)
        #expect(!model.isBusy)
        #expect(failures == [SettingsFailure(title: "Couldn't Switch Earbuds", message: "Turn on Bluetooth on this Mac and try again.")])
    }

    @Test func pullingDisconnectedEarbudsConnectsAndMarksThemConnected() {
        switcher.devices = [airpods, sony]
        switcher.holdsConnect = true
        defaults.set(sony.address, forKey: PreferenceKeys.primaryEarbudAddress)
        let model = makeModel()

        model.toggle()
        #expect(switcher.connectAddresses == [sony.address])
        #expect(model.isBusy)
        #expect(model.tile?.state == "Switching…")

        switcher.finishConnect(.success(()))
        #expect(!model.isBusy)
        #expect(model.primaryDevice?.isConnected == true)
        #expect(model.tile == PhoneControlTile(.earbuds, "Sony WH-1000XM5", state: "Connected", symbol: "headphones", isOn: true))
    }

    @Test func releasingConnectedEarbudsDisconnectsAndMarksThemDisconnected() {
        switcher.devices = [airpods, sony]
        defaults.set(airpods.address, forKey: PreferenceKeys.primaryEarbudAddress)
        let model = makeModel()

        model.toggle()

        #expect(switcher.disconnectAddresses == [airpods.address])
        #expect(!model.isBusy)
        #expect(model.primaryDevice?.isConnected == false)
        #expect(model.tile == PhoneControlTile(.earbuds, "AirPods", state: "Off", symbol: "headphones"))
    }

    @Test func failedConnectionClearsBusyAndKeepsEarbudsDisconnected() {
        switcher.devices = [sony]
        switcher.holdsConnect = true
        defaults.set(sony.address, forKey: PreferenceKeys.primaryEarbudAddress)
        let model = makeModel()
        var failures: [SettingsFailure] = []
        model.presentFailure = { failures.append($0) }

        model.toggle()
        switcher.finishConnect(.failure(BluetoothEarbudSwitcherError.connectFailed(-1)))

        #expect(!model.isBusy)
        #expect(model.primaryDevice?.isConnected == false)
        #expect(failures == [SettingsFailure(title: "Couldn't Switch Earbuds", message: "The earbuds didn't respond. Try again.")])
    }

    @Test func failedDisconnectKeepsEarbudsConnectedAndReportsFailure() {
        switcher.devices = [airpods]
        switcher.disconnectResult = .failure(BluetoothEarbudSwitcherError.disconnectFailed(-1))
        defaults.set(airpods.address, forKey: PreferenceKeys.primaryEarbudAddress)
        let model = makeModel()
        var failures: [SettingsFailure] = []
        model.presentFailure = { failures.append($0) }

        model.toggle()

        #expect(model.primaryDevice?.isConnected == true)
        #expect(failures == [SettingsFailure(title: "Couldn't Switch Earbuds", message: "The earbuds didn't respond. Try again.")])
    }

    @Test func missingPrimaryReportsFailureWithoutConnecting() {
        defaults.set(airpods.address, forKey: PreferenceKeys.primaryEarbudAddress)
        switcher.devices = [sony]
        let model = makeModel()
        var failures: [SettingsFailure] = []
        model.presentFailure = { failures.append($0) }

        model.toggle()

        #expect(switcher.connectAddresses.isEmpty)
        #expect(switcher.disconnectAddresses.isEmpty)
        #expect(failures == [SettingsFailure(title: "Couldn't Switch Earbuds", message: "This Mac no longer has that earbud paired.")])
    }

    // MARK: - Device filtering

    @Test(arguments: [
        (UInt32(0x100), UInt32(0x01), true),
        (UInt32(0x000), UInt32(0x04), true),
        (UInt32(0x140), UInt32(0x00), true),
        (UInt32(0x000), UInt32(0x00), false),
        (UInt32(0x200), UInt32(0x02), false),
    ])
    func audioDeviceDetectionUsesAudioServiceOrMajorClass(service: UInt32, major: UInt32, expected: Bool) {
        #expect(BluetoothEarbudSwitcher.isAudioDevice(serviceClassMajor: service, deviceClassMajor: major) == expected)
    }
}

@MainActor
private final class FakeBluetoothSwitcher: BluetoothEarbudSwitching {
    var bluetoothOn = true
    var devices: [BluetoothAudioDevice] = []
    var holdsConnect = false
    var disconnectResult: Result<Void, Error> = .success(())
    private(set) var connectAddresses: [String] = []
    private(set) var disconnectAddresses: [String] = []
    private var pending: (@MainActor @Sendable (Result<Void, Error>) -> Void)?

    func isBluetoothOn() -> Bool {
        bluetoothOn
    }

    func pairedAudioDevices() -> [BluetoothAudioDevice] {
        devices
    }

    func connect(address: String, completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void) {
        connectAddresses.append(address)
        if holdsConnect {
            pending = completion
        } else {
            completion(.success(()))
        }
    }

    func disconnect(address: String) -> Result<Void, Error> {
        disconnectAddresses.append(address)
        return disconnectResult
    }

    func finishConnect(_ result: Result<Void, Error>) {
        let completion = pending
        pending = nil
        completion?(result)
    }
}

private final class InMemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]

    init() {
        super.init(suiteName: nil)!
    }

    override func object(forKey defaultName: String) -> Any? {
        values[defaultName]
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        values[defaultName] = value
    }

    override func removeObject(forKey defaultName: String) {
        values[defaultName] = nil
    }

    override func string(forKey defaultName: String) -> String? {
        values[defaultName] as? String
    }

    override func bool(forKey defaultName: String) -> Bool {
        values[defaultName] as? Bool ?? false
    }
}
