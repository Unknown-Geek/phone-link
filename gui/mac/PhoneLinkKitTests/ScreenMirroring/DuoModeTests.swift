import Foundation
import PhoneLinkEngine
import Testing
@testable import PhoneLinkKit

struct DuoModeTests {
    @Test func inUseElsewhereMirrorErrorShowsTakeOverBanner() {
        let overlay = MirrorOverlay.error(
            MirrorError(code: 83, kind: .inUseElsewhere, action: .connect),
            dismissible: false,
            name: "Pixel",
            phoneName: "Pixel"
        )
        guard case let .message(_, title, _, buttons) = overlay else {
            Issue.record("Expected message overlay for inUseElsewhere")
            return
        }
        #expect(title == String(localized: "Your phone screen is currently in use on another computer"))
        #expect(buttons.count == 1)
        #expect(buttons[0].action == .takeOver)
        #expect(buttons[0].title == String(localized: "Try Taking Over"))
    }

    @MainActor
    @Test func cameraInUseErrorExplainsOtherDeviceUsage() {
        let text = ConnectedCameraModel.errorText(.cameraInUse)
        #expect(text.title == String(localized: "Your phone's camera is in use on another device or app"))
        let maxText = ConnectedCameraModel.errorText(.maxCamerasInUse)
        #expect(maxText.title == text.title)
    }
}
