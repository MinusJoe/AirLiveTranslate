#if os(iOS)
import XCTest
@testable import AirPodsTranslator

final class DialogueOwnershipTests: XCTestCase {
    @MainActor
    func testBrowsingAndReopeningDoNotRequestAMicrophone() {
        let live = TranslationViewModel()
        let group = live.dialogue
        group.open()
        XCTAssertTrue(group === live.dialogue)
        XCTAssertTrue(group.phase == .idle)
        XCTAssertFalse(live.dialogueOwnsAudio)
        XCTAssertTrue(live.canConfigure)
    }

    @MainActor
    func testLivePreparationBlocksGroupEvenIfThePageIsOpen() {
        let live = TranslationViewModel()
        live.requestPreparation()
        let group = live.dialogue
        group.open()
        group.start()
        XCTAssertTrue(live.isBusy)
        XCTAssertFalse(live.dialogueOwnsAudio)
        XCTAssertTrue(group.phase == .idle)
        live.stop()
    }

    @MainActor
    func testGroupLeaseBlocksRealtimePreparationAndCheckingAudioUntilReleased() {
        let live = TranslationViewModel()
        XCTAssertTrue(live.reserveDialogueAudio())
        live.requestPreparation()
        live.checkAudio()
        live.start()
        XCTAssertFalse(live.isBusy)
        XCTAssertFalse(live.canConfigure)
        live.releaseDialogueAudio()
        XCTAssertTrue(live.canConfigure)
    }

    @MainActor
    func testOldControlReceiptsDoNotClaimTheCurrentBuild() throws {
        let id = UUID()
        let recent = ControlTapReceipt(id: id, time: Date(), status: "记录")
        let installed = try XCTUnwrap(ControlTapReceipt.installedVersion)
        let data = try JSONEncoder().encode(recent)
        XCTAssertEqual(try JSONDecoder().decode(ControlTapReceipt.self, from: data).appVersion, installed)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old.removeValue(forKey: "appVersion")
        let restored = try JSONDecoder().decode(ControlTapReceipt.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(restored.appVersion)
        XCTAssertNil(restored.origin)
        XCTAssertEqual(restored.id, id)
        XCTAssertEqual(restored.status, recent.status)
    }

    @MainActor
    func testSeparateControlReceiptsSurviveRelaunchAndOpeningNeverStartsCapture() async throws {
        let suite = "AirLiveEntrypoints." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let live = TranslationViewModel(defaults: defaults)
        let legacy = ControlTapReceipt(id: UUID(), time: Date(), status: "旧版本")
        defaults.set(try JSONEncoder().encode(legacy), forKey: ControlTapReceipt.key)
        XCTAssertNil(TranslationViewModel(defaults: defaults).lastControlTap?.origin)
        XCTAssertTrue(live.reserveDialogueAudio())
        for entry in [ControlEntry.tile, .shortcut, .tile] {
            do {
                try await live.toggleFromControl(origin: entry) { _ in XCTFail("Unexpected confirmation") }
                XCTFail("The control must respect the current dialogue")
            } catch {
                XCTAssertEqual(live.lastControlTap?.origin, entry)
                XCTAssertEqual(live.lastControlTap?.status, "请先结束当前对话或重播。")
            }
        }
        XCTAssertEqual(live.controlReceipts.count, 2)
        let ids = live.controlReceipts.map(\.id)
        live.recordOpenControl()
        XCTAssertEqual(live.lastControlTap?.origin, .openApp)
        XCTAssertTrue(live.dialogueOwnsAudio)
        XCTAssertFalse(live.inputActive)
        live.releaseDialogueAudio()
        let fresh = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(fresh.controlReceipts.compactMap(\.origin), [.openApp, .tile, .shortcut])
        XCTAssertEqual(Array(fresh.controlReceipts.dropFirst().map(\.id)), ids)
        XCTAssertFalse(fresh.inputActive)
    }

    @MainActor
    func testControlRefusesToInterruptDialogueOrStartScreenSharing() async throws {
        let suite = "AirLiveControl." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let live = TranslationViewModel(defaults: defaults)
        XCTAssertTrue(live.reserveDialogueAudio())
        do {
            try await live.toggleFromControl { _ in XCTFail("Unexpected confirmation") }
            XCTFail("A system control must respect dialogue ownership")
        } catch {
            XCTAssertTrue(live.dialogueOwnsAudio)
            XCTAssertEqual(live.lastControlTap?.status, "请先结束当前对话或重播。")
        }
        live.releaseDialogueAudio()
        live.liveInput = .appPlayback
        do {
            try await live.toggleFromControl { _ in XCTFail("Unexpected confirmation") }
            XCTFail("Screen sharing requires its own system picker")
        } catch {
            XCTAssertEqual(live.state, .idle)
            XCTAssertTrue(live.lastControlTap?.status.contains("系统共享") == true)
            let restored = TranslationViewModel(defaults: defaults)
            XCTAssertEqual(restored.lastControlTap?.id, live.lastControlTap?.id)
            XCTAssertEqual(restored.lastControlTap?.status, live.lastControlTap?.status)
        }
        live.pauseFromActivity("expired-session")
        XCTAssertEqual(live.state, .idle)
    }

    @MainActor
    func testSelectingPhoneModeChangesOnlyTheDialogueAndDoesNotTakeAudio() throws {
        let suite = "DialogueOwnershipTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let live = TranslationViewModel(defaults: defaults)
        live.captureSource = .headset
        live.outputSide = .left
        let group = live.dialogue
        group.selectDevice(.phone)
        group.open()
        XCTAssertEqual(group.device, .phone)
        XCTAssertEqual(live.captureSource, .headset)
        XCTAssertEqual(live.outputSide, .left)
        XCTAssertFalse(live.dialogueOwnsAudio)
        live.requestPreparation()
        group.selectDevice(.headphones)
        XCTAssertEqual(group.device, .phone)
        live.stop()
    }
}
#endif
