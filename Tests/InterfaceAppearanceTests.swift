#if os(iOS)
import AppIntents
import SwiftUI
import UIKit
import XCTest
@testable import AirPodsTranslator

@MainActor
final class InterfaceAppearanceTests: XCTestCase {
    func testPromptCancelAndStaleTapsCannotRunDestructiveAction() throws {
        let presenter = PromptPresenter()
        var visible = true
        var cleared = 0
        var cancelled = 0
        let active = Binding(get: { visible }, set: { visible = $0 })
        let clear = PromptAction("清空", .trash, destructive: true) { cleared += 1 }
        let prompt = ActionPrompt("清空记录？", primary: clear, onCancel: { cancelled += 1 })
        let owner = UUID()
        presenter.show(prompt, owner: owner, presented: active)
        let old = try XCTUnwrap(presenter.current)
        presenter.finish(old.id)
        XCTAssertFalse(visible)
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(cleared, 0)
        visible = true
        presenter.show(prompt, owner: owner, presented: active)
        let current = try XCTUnwrap(presenter.current)
        presenter.finish(old.id, action: clear)
        XCTAssertEqual(presenter.current?.id, current.id)
        XCTAssertEqual(cleared, 0)
        presenter.finish(current.id, action: clear)
        presenter.finish(current.id, action: clear)
        XCTAssertEqual(cleared, 1)
        XCTAssertEqual(cancelled, 1)
        XCTAssertNil(presenter.current)
    }

    func testEndPromptHasSeparateReviewAndDiscardActions() throws {
        let presenter = PromptPresenter()
        let owner = UUID()
        var visible = true
        var events: [String] = []
        let active = Binding(get: { visible }, set: { visible = $0 })
        let prompt = ActionPrompt("结束听译？", primary: PromptAction("查看纪要", .minutes) {
            events.append("review")
        }, alternate: PromptAction("清空字幕", .trash, destructive: true) {
            events.append("discard")
        })
        presenter.show(prompt, owner: owner, presented: active)
        let first = try XCTUnwrap(presenter.current)
        XCTAssertEqual(first.prompt.primary.icon, .minutes)
        XCTAssertTrue(first.prompt.alternate?.destructive == true)
        presenter.finish(first.id, action: first.prompt.primary)
        visible = true
        presenter.show(prompt, owner: owner, presented: active)
        let second = try XCTUnwrap(presenter.current)
        visible = false
        presenter.finish(second.id, action: second.prompt.alternate)
        XCTAssertEqual(events, ["review"])
        XCTAssertNil(presenter.current)
    }

    func testSaveFeedbackFollowsTheFrontSheetAndSurvivesEditorDismissal() throws {
        let feedback = SaveFeedback()
        let root = UUID(), sheet = UUID(), editor = UUID()
        feedback.attach(root)
        feedback.attach(sheet)
        feedback.attach(editor)
        feedback.attach(editor)
        feedback.show("已保存")
        let current = try XCTUnwrap(feedback.visibleNotice(for: editor))
        XCTAssertNil(feedback.visibleNotice(for: sheet))
        XCTAssertNil(feedback.visibleNotice(for: root))
        feedback.detach(editor)
        XCTAssertEqual(feedback.visibleNotice(for: sheet)?.id, current.id)
        feedback.detach(sheet)
        XCTAssertEqual(feedback.visibleNotice(for: root)?.id, current.id)
    }

    func testEarlierSaveCannotDismissNewerNotice() throws {
        let feedback = SaveFeedback()
        feedback.show("已保存")
        let earlier = try XCTUnwrap(feedback.notice?.id)
        feedback.show("已保存")
        let mostRecent = try XCTUnwrap(feedback.notice?.id)
        XCTAssertNotEqual(earlier, mostRecent)
        feedback.expire(earlier)
        XCTAssertEqual(feedback.notice?.id, mostRecent)
        feedback.expire(mostRecent)
        XCTAssertNil(feedback.notice)
    }

    func testTimingPersistsWithoutChangingAudioOwnershipOrLanguage() throws {
        let suite = "VoxTranslate.Timing." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(model.listeningTiming, .clause)
        XCTAssertEqual(model.interpretationSpeed, .balanced)
        model.selectTiming(.sentence)
        let next = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(next.listeningTiming, .sentence)
        XCTAssertEqual(next.direction, .fixed(.standard))
        XCTAssertEqual(next.state, .idle)
        XCTAssertTrue(next.reserveDialogueAudio())
        next.selectTiming(.clause)
        XCTAssertEqual(next.listeningTiming, .sentence)
        next.releaseDialogueAudio()
        next.selectTiming(.clause)
        XCTAssertEqual(next.listeningTiming, .clause)
    }

    func testAutomaticInputSurvivesRelaunchAndCanReturnToAFixedPair() throws {
        let suite = "AirLiveAutomaticSource." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let live = TranslationViewModel(defaults: defaults)
        XCTAssertFalse(live.automaticSource)
        live.selectDirection(.automatic(.english))
        XCTAssertEqual(live.target, .english)
        XCTAssertEqual(live.direction.destination(for: .english), .chinese)
        XCTAssertEqual(live.direction.destination(for: .chinese), .english)
        live.dialogue.selectLanguage(nil)
        let restored = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(restored.direction, .automatic(.english))
        XCTAssertTrue(restored.dialogue.automaticLanguage)
        restored.selectLanguagePair(.standard)
        XCTAssertEqual(restored.direction, .fixed(.standard))
        XCTAssertEqual(restored.state, .idle)
    }

    func testTimingAndSpeedShareDirectionAndPersistIndependently() throws {
        let suite = "DuoWave.styles." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let live = TranslationViewModel(defaults: defaults)
        live.selectDirection(.automatic(.japanese))
        for speed in InterpretationSpeed.allCases {
            live.selectInterpretationSpeed(speed)
            for timing in ListeningTiming.allCases {
                live.selectTiming(timing)
                let restored = TranslationViewModel(defaults: defaults)
                XCTAssertEqual(restored.listeningTiming, timing)
                XCTAssertEqual(restored.interpretationSpeed, speed)
                XCTAssertEqual(restored.direction, .automatic(.japanese))
                XCTAssertEqual(restored.state, .idle)
            }
        }
        XCTAssertEqual(live.interpretationSpeed, .accurate)
        XCTAssertTrue(live.reserveDialogueAudio())
        live.selectTiming(.clause)
        live.selectDirection(.automatic(.english))
        XCTAssertEqual(live.listeningTiming, .sentence)
        XCTAssertEqual(live.direction, .automatic(.japanese))
        live.releaseDialogueAudio()
    }

    func testSettingsRelaunchRestoresPreferencesWithoutStartingAudio() throws {
        let suite = "AirLiveSettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let live = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(live.languagePair, .standard)
        XCTAssertEqual(live.captureSource, .automatic)
        XCTAssertEqual(live.outputSide, .both)
        XCTAssertEqual(live.listeningTiming, .clause)
        live.sourceVariant = .englishUK
        let direction = LiveLanguagePair(source: .english, target: .japanese)
        live.selectLanguagePair(direction)
        live.adaptiveRateEnabled = false
        live.speakingRate = 0.42
        live.selectMicrophone(.phone)
        live.liveInput = .appPlayback

        let restored = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(restored.languagePair, direction)
        XCTAssertEqual(restored.sourceVariant, .englishUK)
        XCTAssertEqual(restored.captureSource, .phone)
        XCTAssertEqual(restored.liveInput, LiveAudioInput.supportsAppPlayback ? .appPlayback : .microphone)
        XCTAssertEqual(restored.speakingRate, 0.42, accuracy: 0.001)
        XCTAssertFalse(restored.adaptiveRateEnabled)
        XCTAssertEqual(restored.state, .idle)
        XCTAssertTrue(restored.liveProfile.allowsStart(approved: nil))
    }

    func testFaceToFaceStartsInAutomaticAndRemembersExplicitOrLegacyFixedLanguages() throws {
        let suite = "AirLiveFaceToFace." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = TranslationViewModel(defaults: defaults)
        XCTAssertTrue(first.dialogue.automaticLanguage)
        let french = try XCTUnwrap(AppLanguage(rawValue: "fr"))
        first.dialogue.selectLanguage(french)
        let fixed = TranslationViewModel(defaults: defaults)
        XCTAssertFalse(fixed.dialogue.automaticLanguage)
        XCTAssertEqual(fixed.dialogue.language, french)
        defaults.removeObject(forKey: "dialogue.automaticLanguage")
        let legacy = TranslationViewModel(defaults: defaults)
        XCTAssertFalse(legacy.dialogue.automaticLanguage)
        legacy.dialogue.selectLanguage(nil)
        let restored = TranslationViewModel(defaults: defaults)
        XCTAssertTrue(restored.dialogue.automaticLanguage)
        XCTAssertEqual(restored.dialogue.phase, .idle)
    }

    func testChangingHomeLanguagePreservesFixedEnglishListening() throws {
        let suite = "VoxTranslate.fixedListening." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let live = TranslationViewModel(defaults: defaults)
        live.selectHomeLanguage(.japanese)
        XCTAssertEqual(live.direction, .fixed(.standard))
        XCTAssertEqual(live.dialogue.homeLanguage, .japanese)
        XCTAssertEqual(live.state, .idle)
    }

    func testDirectionsShareHomeLanguageWithoutStartingAudio() throws {
        let suite = "DuoWave.languages." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let live = TranslationViewModel(defaults: defaults)
        live.selectDirection(.automatic(.chinese))
        live.dialogue.selectLanguage(.japanese)
        live.selectHomeLanguage(.japanese)
        XCTAssertEqual(live.direction, .automatic(.japanese, home: .japanese))
        XCTAssertEqual(live.dialogue.language, .chinese)
        let french = try XCTUnwrap(AppLanguage(rawValue: "fr"))
        live.selectDirection(.automatic(french, home: .japanese))
        live.dialogue.selectLanguage(.chinese)
        let next = TranslationViewModel(defaults: defaults)
        XCTAssertEqual(next.direction.destination(for: french), .japanese)
        XCTAssertEqual(next.dialogue.homeLanguage, .japanese)
        XCTAssertEqual(next.dialogue.language, .chinese)
        XCTAssertEqual(next.state, .idle)
        XCTAssertFalse(next.dialogueOwnsAudio)
        let resources = ModelResource.dialogue(partner: .korean, enrollment: false, localTranslation: true, home: french)
        XCTAssertTrue(resources.contains(.worldSpeech))
        XCTAssertTrue(resources.contains(.translation(.korean, french)))
        XCTAssertTrue(resources.contains(.translation(french, .korean)))
        XCTAssertFalse(resources.contains(.multilingual))
    }

    func testFaceToFaceShortcutsAndPrimaryControlFitOneRow() {
        let bar = DialogueActionBar(title: "结束对话", symbol: .stop, showsQuestions: true,
                                    questionsEnabled: true, toggle: {}, ask: { _ in })
        let normal = UIHostingController(rootView: bar.environment(\.dynamicTypeSize, .large))
        for width: CGFloat in [280, 335, 390] {
            let size = normal.sizeThatFits(in: CGSize(width: width, height: 200))
            XCTAssertLessThanOrEqual(size.width, width)
            XCTAssertGreaterThanOrEqual(size.height, 44)
            XCTAssertLessThanOrEqual(size.height, 60)
        }
        let accessible = UIHostingController(rootView: bar.environment(\.dynamicTypeSize, .accessibility3))
        let size = accessible.sizeThatFits(in: CGSize(width: 280, height: 400))
        XCTAssertLessThanOrEqual(size.width, 280)
        XCTAssertGreaterThanOrEqual(size.height, 44)
    }

    func testReadingToolbarWrapsLongLabelsAndKeepsItsControlsAtAccessibilitySizes() {
        let bar = TranscriptToolsRow(layout: .constant(.article)) {
            Text("葡萄牙语 → 西班牙语").frame(width: 145, height: 44)
        } tool: {
            Text("手机收音 · 耳机播报").frame(width: 120, height: 44)
        }
        let normal = UIHostingController(rootView: bar.environment(\.dynamicTypeSize, .large))
        let wide = normal.sizeThatFits(in: CGSize(width: 400, height: 300))
        let narrow = normal.sizeThatFits(in: CGSize(width: 275, height: 300))
        XCTAssertLessThanOrEqual(wide.height, 45)
        XCTAssertGreaterThanOrEqual(narrow.height, 88)
        XCTAssertLessThanOrEqual(narrow.width, 275)
        let accessible = UIHostingController(rootView: bar.environment(\.dynamicTypeSize, .accessibility3))
        let large = accessible.sizeThatFits(in: CGSize(width: 400, height: 600))
        XCTAssertGreaterThanOrEqual(large.height, 88)
        XCTAssertLessThanOrEqual(large.width, 400)
    }

    func testAllInterfaceSymbolsAndHeaderMarkExistOnTheRunningOS() {
        XCTAssertNotNil(UIImage(systemName: ListeningControlIdentity.symbol))
        XCTAssertNotNil(UIImage(systemName: ListeningControlIdentity.openSymbol))
        XCTAssertNotEqual(ListeningControlIdentity.kind, ListeningControlIdentity.openKind)
        XCTAssertFalse(ControlListeningIntent.isDiscoverable)
        XCTAssertFalse(OpenAirLiveIntent.isDiscoverable)
        if #available(iOS 27.0, *) {
            XCTAssertEqual(ToggleListeningIntent.allowedExecutionTargets, .main)
            XCTAssertEqual(ControlListeningIntent.allowedExecutionTargets, .main)
            XCTAssertEqual(OpenAirLiveIntent.allowedExecutionTargets, .main)
            XCTAssertEqual(PauseListeningIntent.allowedExecutionTargets, .main)
        }
        for symbol in AirLiveSymbol.allCases {
            XCTAssertNotNil(UIImage(systemName: symbol.rawValue), symbol.rawValue)
        }
        XCTAssertNotNil(UIImage(named: "BrandMark", in: .main, compatibleWith: nil))
    }

    func testHostContainsControlExecutableAndExtensionDeclaration() {
        XCTAssertEqual(ListeningControlStatus.extensionStatus(in: .main), "已嵌入")
    }

    func testConfiguredControlsDoNotImplyReceivedAction() {
        let listen = ListeningControlIdentity.kind
        let open = ListeningControlIdentity.openKind
        XCTAssertEqual(ListeningControlStatus.configurationLabel(kinds: ["other"]), "未返回 VoxTranslate 控件")
        XCTAssertEqual(ListeningControlStatus.configurationLabel(kinds: [open, open]), "已配置打开 VoxTranslate")
        XCTAssertEqual(ListeningControlStatus.configurationLabel(kinds: [listen]), "已配置实时听译")
        XCTAssertEqual(ListeningControlStatus.configurationLabel(kinds: [open, listen]), "两项均已配置")
    }

    func testMetadataInspectionSeparatesExtensionActionsFromHostShortcut() throws {
        let actions = ["ControlListeningIntent": [:], "OpenAirLiveIntent": [:], "PauseListeningIntent": [:]] as [String: [String: String]]
        let widget = try JSONSerialization.data(withJSONObject: ["actions": actions])
        XCTAssertEqual(ListeningControlStatus.actionStatus(data: widget, host: false), "已找到")
        XCTAssertEqual(ListeningControlStatus.actionStatus(data: widget, host: true), "未找到听译快捷指令")
        var host = actions
        host["ToggleListeningIntent"] = [:]
        let body: [String: Any] = ["actions": host, "autoShortcuts": [["actionIdentifier": "ToggleListeningIntent"]]]
        let app = try JSONSerialization.data(withJSONObject: body)
        XCTAssertEqual(ListeningControlStatus.actionStatus(data: app, host: true), "已找到")
        XCTAssertEqual(ListeningControlStatus.actionStatus(data: Data("{}".utf8), host: false), "无法判断")
        XCTAssertEqual(ListeningControlStatus.actionStatus(data: Data(), host: true), "无法判断")
    }

    func testControlChecksFileModeSeparatelyFromAppProcessAccess() {
        XCTAssertEqual(ListeningControlStatus.permissionLabel(mode: nil), "无法读取文件权限")
        XCTAssertEqual(ListeningControlStatus.permissionLabel(mode: 0o100755), "0755 · 执行位齐全")
        XCTAssertEqual(ListeningControlStatus.permissionLabel(mode: 0o644), "0644 · 缺少执行位")
        XCTAssertEqual(ListeningControlStatus.permissionLabel(mode: 0o700), "0700 · 部分执行位缺失")
    }

    func testAdaptiveRowStacksWholeLabelsWhenSpaceRunsOut() {
        let view = AdaptiveRow {
            Text("English").frame(width: 100, height: 44)
            Text("日本語").frame(width: 100, height: 44)
        }
        let host = UIHostingController(rootView: view)
        let wide = host.sizeThatFits(in: CGSize(width: 320, height: 500))
        let narrow = host.sizeThatFits(in: CGSize(width: 160, height: 500))
        XCTAssertLessThanOrEqual(wide.height, 45)
        XCTAssertGreaterThanOrEqual(narrow.height, 88)
        XCTAssertLessThanOrEqual(narrow.width, 160)
    }

    func testDeviceLensFitsCompactWidthWithEachDeviceSelected() {
        let choices: [GlassChoice<DialogueDevice?>] = [
            GlassChoice(id: nil, title: "自动"), GlassChoice(id: .phone, title: "仅用手机"),
            GlassChoice(id: .headphones, title: "使用耳机")
        ]
        for choice in choices {
            let bar = GlassChoiceBar("对话设备", selection: .constant(choice.id), choices: choices)
            let host = UIHostingController(rootView: bar.environment(\.dynamicTypeSize, .xxxLarge))
            let size = host.sizeThatFits(in: CGSize(width: 280, height: 240))
            XCTAssertLessThanOrEqual(size.width, 280)
            XCTAssertGreaterThanOrEqual(size.height, 44)
        }
    }

    func testDeviceLensTracksContinuouslyAndSelectsOnlyInsideTheTrack() {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 44)
        var touch = LensContact(at: CGPoint(x: 50, y: 22))
        XCTAssertEqual(touch.position(at: touch.start, in: bounds, count: 3), 0)
        XCTAssertEqual(touch.position(at: CGPoint(x: 175, y: 22), in: bounds, count: 3), 1.25)
        XCTAssertEqual(touch.position(at: CGPoint(x: 280, y: 22), in: bounds, count: 3), 2)
        XCTAssertNil(touch.position(at: CGPoint(x: 305, y: 22), in: bounds, count: 3))
    }

    func testVerticalScrollDoesNotBecomeADeviceChoiceAfterReentry() {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 44)
        var touch = LensContact(at: CGPoint(x: 145, y: 22))
        XCTAssertNil(touch.position(at: CGPoint(x: 146, y: 32), in: bounds, count: 3))
        XCTAssertNil(touch.position(at: CGPoint(x: 250, y: 22), in: bounds, count: 3))
    }
}
#endif
