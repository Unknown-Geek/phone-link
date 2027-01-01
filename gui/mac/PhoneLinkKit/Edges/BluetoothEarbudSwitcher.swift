import CoreAudio
import Foundation
import IOBluetooth

/// A paired Bluetooth audio device the user can pull to this Mac or release back to the phone.
public struct BluetoothAudioDevice: Equatable, Identifiable, Sendable {
    public let address: String
    public let name: String
    public let isConnected: Bool

    public var id: String { address }

    public init(address: String, name: String, isConnected: Bool) {
        self.address = address
        self.name = name
        self.isConnected = isConnected
    }
}

/// What the Mac's Bluetooth radio offers the earbud switcher; mocked in tests.
@MainActor
public protocol BluetoothEarbudSwitching: AnyObject {
    func isBluetoothOn() -> Bool
    func pairedAudioDevices() -> [BluetoothAudioDevice]
    func connect(address: String, completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void)
    func disconnect(address: String) -> Result<Void, Error>
}

/// The Mac's own Bluetooth radio over `IOBluetooth`: paired audio devices, baseband connections, and
/// switching the default output to the headset once it connects. IOBluetooth delivers its callbacks
/// on the main run loop, so this adapter runs on the main actor.
@MainActor
public final class BluetoothEarbudSwitcher: BluetoothEarbudSwitching {
    private var pendingTargets: [EarbudConnectionTarget] = []

    public init() {}

    public func isBluetoothOn() -> Bool {
        guard let controller = IOBluetoothHostController.default() else { return false }
        return controller.powerState == kBluetoothHCIPowerStateON
    }

    public func pairedAudioDevices() -> [BluetoothAudioDevice] {
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        return paired.compactMap { device in
            guard let address = device.addressString,
                  Self.isAudioDevice(serviceClassMajor: device.serviceClassMajor, deviceClassMajor: device.deviceClassMajor)
            else { return nil }
            return BluetoothAudioDevice(address: address, name: device.name ?? address, isConnected: device.isConnected())
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func connect(address: String, completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void) {
        guard let device = IOBluetoothDevice(addressString: address) else {
            completion(.failure(BluetoothEarbudSwitcherError.notFound))
            return
        }
        if device.isConnected() {
            Self.selectDefaultOutput(named: device.name ?? "")
            completion(.success(()))
            return
        }

        let name = device.name ?? address
        let target = EarbudConnectionTarget(deviceName: name, completion: completion) { [weak self] finished in
            self?.pendingTargets.removeAll { $0 === finished }
        }
        pendingTargets.append(target)
        let status = device.openConnection(target)
        guard status == kIOReturnSuccess else {
            pendingTargets.removeAll { $0 === target }
            completion(.failure(BluetoothEarbudSwitcherError.connectFailed(Int32(status))))
            return
        }
    }

    public func disconnect(address: String) -> Result<Void, Error> {
        guard let device = IOBluetoothDevice(addressString: address) else {
            return .failure(BluetoothEarbudSwitcherError.notFound)
        }
        guard device.isConnected() else { return .success(()) }
        let status = device.closeConnection()
        guard status == kIOReturnSuccess else {
            return .failure(BluetoothEarbudSwitcherError.disconnectFailed(Int32(status)))
        }
        return .success(())
    }

    /// Whether a device's class of device marks it as audio (A2DP/HandsFree headsets and speakers):
    /// the audio service class bit or the audio device class major.
    nonisolated public static func isAudioDevice(serviceClassMajor: UInt32, deviceClassMajor: UInt32) -> Bool {
        let audioService = serviceClassMajor & UInt32(kBluetoothServiceClassMajorAudio) != 0
        let audioMajor = deviceClassMajor == UInt32(kBluetoothDeviceClassMajorAudio)
        return audioService || audioMajor
    }

    /// Best effort: while the headset connects, make it this Mac's default output if macOS lists it
    /// as an output device by the same name.
    nonisolated static func selectDefaultOutput(named name: String) {
        guard !name.isEmpty else { return }

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &devicesAddress, 0, nil, &size) == noErr,
              size > 0
        else { return }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devicesAddress, 0, nil, &size, &devices) == noErr
        else { return }

        guard let output = devices.first(where: { hasOutputStreams($0) && sameDeviceName(deviceName($0), name) }) else { return }

        var defaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var selected = output
        _ = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddress,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &selected
        )
    }

    private nonisolated static func hasOutputStreams(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return false }
        return size > 0
    }

    private nonisolated static func deviceName(_ device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name)
        guard status == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    private nonisolated static func sameDeviceName(_ deviceName: String?, _ expected: String) -> Bool {
        guard let deviceName else { return false }
        return deviceName.compare(expected, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}

public enum BluetoothEarbudSwitcherError: Error, Equatable, Sendable {
    case notFound
    case connectFailed(Int32)
    case disconnectFailed(Int32)
}

/// The target of `openConnection(_:)` (an informal protocol), retained by the adapter until
/// IOBluetooth calls `connectionComplete:status:` on the main run loop.
private final class EarbudConnectionTarget: NSObject, @unchecked Sendable {
    let deviceName: String
    let completion: @MainActor @Sendable (Result<Void, Error>) -> Void
    let finished: @MainActor @Sendable (EarbudConnectionTarget) -> Void
    private var done = false

    init(
        deviceName: String,
        completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void,
        finished: @escaping @MainActor @Sendable (EarbudConnectionTarget) -> Void
    ) {
        self.deviceName = deviceName
        self.completion = completion
        self.finished = finished
    }

    @objc func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        guard !done else { return }
        done = true

        let connectedName = device?.name ?? deviceName
        if status == kIOReturnSuccess {
            BluetoothEarbudSwitcher.selectDefaultOutput(named: connectedName)
        }

        let result: Result<Void, Error> = status == kIOReturnSuccess
            ? .success(())
            : .failure(BluetoothEarbudSwitcherError.connectFailed(Int32(status)))
        let finished = finished
        let completion = completion
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                finished(self)
                completion(result)
            }
        }
    }
}
