import Foundation
import os
import Testing
import PhoneLinkEngine
@testable import PhoneLinkKit

struct PhoneDndFollowTests {
    @Test(arguments: [
        (false, false, false),
        (false, true, false),
        (true, false, false),
        (true, true, true),
    ])
    func suppressionRequiresBothTheSettingAndPhoneDnd(silence: Bool, phoneDnd: Bool, expected: Bool) {
        #expect(UserNotifier.shouldSuppress(silenceDuringPhoneDnd: silence, phoneDndActive: phoneDnd) == expected)
    }

    @Test func gateOffTheMainActorReadsThePreferenceAndSnapshot() {
        let defaults = InMemoryDefaults()
        let snapshot = PhoneDndSnapshot()
        let gate = PhoneDndSilenceGate(snapshot: snapshot, defaults: defaults)
        #expect(!gate.isSilencing)

        snapshot.update(true)
        #expect(!gate.isSilencing)

        defaults.set(true, forKey: PreferenceKeys.silenceNotificationsDuringPhoneDnd)
        #expect(gate.isSilencing)

        snapshot.update(false)
        #expect(!gate.isSilencing)
    }

    @Test func snapshotUpdatesAreVisibleAcrossThreads() async {
        let snapshot = PhoneDndSnapshot()
        #expect(!snapshot.isActive)

        await Task.detached { snapshot.update(true) }.value
        #expect(snapshot.isActive)
    }

    @Test func aSuppressedPostReturnsWithoutReachingTheNotificationCenter() throws {
        let notifier = UserNotifier()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        notifier.shouldSuppressPost = {
            calls.withLock { $0 += 1 }
            return UserNotifier.shouldSuppress(silenceDuringPhoneDnd: true, phoneDndActive: true)
        }
        let notification = SystemNotification(
            id: "test/1",
            threadId: nil,
            title: "Title",
            subtitle: nil,
            body: "Body",
            alert: true,
            actions: [],
            userInfo: [:],
            image: nil
        )

        try notifier.post(notification: notification)

        #expect(calls.withLock { $0 } == 1)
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

    override func bool(forKey defaultName: String) -> Bool {
        values[defaultName] as? Bool ?? false
    }
}
