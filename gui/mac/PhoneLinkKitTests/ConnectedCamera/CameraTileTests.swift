import Foundation
import Testing
import PhoneLinkEngine
@testable import PhoneLinkKit

@MainActor
struct CameraTileTests {
    private func makeModel(_ status: PhoneCameraStatus) -> (ConnectedCameraModel, FakeConnectedCameraApi) {
        let api = FakeConnectedCameraApi(status: status)
        let model = ConnectedCameraModel(
            api: api,
            hub: EngineEventHub(),
            activator: CameraExtensionActivator(),
            camera: PhoneCameraAdapter()
        )
        model.reload()
        return (model, api)
    }

    @Test func tileIsAbsentWithoutPhoneCameraSupport() {
        let (model, api) = makeModel(makeCameraStatus(supported: false))
        #expect(model.tile == nil)
        model.toggleCamera()
        #expect(api.enabledCalls.isEmpty)
    }

    @Test func idleTileShowsTheSettingAndTogglesUseAsACamera() {
        let (model, api) = makeModel(makeCameraStatus(cameraEnabled: false))
        #expect(model.tile == PhoneControlTile(.camera, "Virtual Webcam", state: "Off", symbol: "web.camera"))

        model.toggleCamera()
        #expect(api.enabledCalls == [true])
        #expect(model.tile == PhoneControlTile(.camera, "Virtual Webcam", state: "On", symbol: "web.camera", isOn: true))

        model.toggleCamera()
        #expect(api.enabledCalls == [true, false])
        #expect(model.tile == PhoneControlTile(.camera, "Virtual Webcam", state: "Off", symbol: "web.camera"))
    }

    @Test(arguments: [
        (PhoneCameraState.streaming, "Streaming", true, false, true),
        (.paused, "Paused", true, false, true),
        (.connecting, "Connecting…", false, true, false),
        (.startStreamNotification, "Waiting for Phone", false, false, true),
        (.error, "Error", false, false, true),
        (.terminalError, "Error", false, false, true),
    ])
    func tilesShowTheCameraState(
        state: PhoneCameraState,
        expectedState: String,
        isOn: Bool,
        isBusy: Bool,
        isEnabled: Bool
    ) {
        let (model, _) = makeModel(makeCameraStatus(state: state))
        let tile = model.tile
        #expect(tile?.id == .camera)
        #expect(tile?.title == "Virtual Webcam")
        #expect(tile?.state == expectedState)
        #expect(tile?.symbol == "web.camera")
        #expect(tile?.isOn == isOn)
        #expect(tile?.isBusy == isBusy)
        #expect(tile?.isEnabled == isEnabled)
    }

    @Test func macUnavailableDisablesTheTileAndIgnoresClicks() {
        let (model, api) = makeModel(makeCameraStatus(macAvailable: false, cameraEnabled: false))
        #expect(model.tile == PhoneControlTile(.camera, "Virtual Webcam", state: "Off", symbol: "web.camera", isEnabled: false))

        var opened: [Bool] = []
        model.presentControlWindow = { opened.append($0) }
        model.toggleCamera()

        #expect(api.enabledCalls.isEmpty)
        #expect(opened.isEmpty)
    }

    @Test func clickingAnActiveCameraTileOpensItsControlWindow() {
        let (model, api) = makeModel(makeCameraStatus(state: .streaming))
        var opened: [Bool] = []
        model.presentControlWindow = { opened.append($0) }

        model.toggleCamera()

        #expect(opened == [true])
        #expect(api.enabledCalls.isEmpty)
    }

    @Test func clickingAnIdleTileWithAnOpenControlWindowShowsTheWindowInsteadOfToggling() {
        let (model, api) = makeModel(makeCameraStatus(cameraEnabled: true, controlWindow: true))
        var opened: [Bool] = []
        model.presentControlWindow = { opened.append($0) }

        model.toggleCamera()

        #expect(opened == [true])
        #expect(api.enabledCalls.isEmpty)
    }
}

private func makeCameraStatus(
    macAvailable: Bool = true,
    supported: Bool = true,
    cameraEnabled: Bool = false,
    state: PhoneCameraState = .unregistered,
    controlWindow: Bool = false
) -> PhoneCameraStatus {
    PhoneCameraStatus(
        macAvailable: macAvailable,
        capable: true,
        supported: supported,
        cameraEnabled: cameraEnabled,
        registered: state == .registered || state == .streaming || state == .paused,
        registrationFailed: false,
        permissionRequired: false,
        cameraPermission: true,
        state: state,
        error: .none,
        errorCode: 0,
        errorAction: .none,
        face: .back,
        effects: [],
        selectedEffect: nil,
        batteryLevel: -1,
        isCharging: false,
        lowNetwork: false,
        qrCodeUri: nil,
        controlWindow: controlWindow
    )
}

private final class FakeConnectedCameraApi: ConnectedCameraApiProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var storedStatus: Result<PhoneCameraStatus, FeatureApiError>
    private var enabled: [Bool] = []

    init(status: PhoneCameraStatus) {
        storedStatus = .success(status)
    }

    var enabledCalls: [Bool] {
        lock.withLock { enabled }
    }

    func availabilityChanged() throws {}
    func clientChanged(deviceId: String, started: Bool) throws {}
    func closeControlWindow() throws {}
    func closeFatalError() throws {}
    func pause() throws {}
    func refresh() throws {}
    func requestPermissions() throws {}
    func resume() throws {}
    func retryRegistration() throws {}
    func selectEffect(index: UInt32) throws {}
    func switchCamera(face: PhoneCameraFace) throws {}

    func setCameraEnabled(on: Bool) throws {
        lock.withLock {
            enabled.append(on)
            if case let .success(current) = storedStatus {
                var status = current
                status.cameraEnabled = on
                storedStatus = .success(status)
            }
        }
    }

    func settingsRequestPermission() async throws -> Bool {
        true
    }

    func status(locale: String) throws -> PhoneCameraStatus {
        try lock.withLock { storedStatus }.get()
    }
}
