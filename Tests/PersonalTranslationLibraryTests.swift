#if os(iOS)
import Foundation
import XCTest
@testable import AirPodsTranslator

/// Every network request is intercepted. A private string appearing in a
/// follow-up context, or a model request for an exact saved phrase, fails.
private final class PersonalMemoryMock: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 2048)
            while true {
                let count = stream.read(&buffer, maxLength: 2048)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let raw = String(decoding: data, as: UTF8.self)
        let url = request.url!
        let comparison = url.path.hasPrefix("/compare/")
        let valid = comparison ? raw.contains("PRIVATE_TOKEN") :
            raw.contains("Ordinary input") && !raw.contains("PRIVATE_TOKEN") && !raw.contains("PRIVATE_RESULT")
        let response = HTTPURLResponse(url: url, statusCode: valid ? 200 : 403, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type":"application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"status":"completed","output_text":"模型结果"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class PersonalTranslationLibraryTests: XCTestCase {
    private let stored = PersonalTranslationEntry(source: .english, target: .chinese, original: "PRIVATE_TOKEN",
                                                  corrected: "PRIVATE_TOKEN", translated: "PRIVATE_RESULT")
    private func model(comparing: Bool = false) -> CustomMeetingModel {
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [PersonalMemoryMock.self]
        let config = MeetingConnection(baseURL: "https://fixture.invalid/" + (comparing ? "compare" : "regular"), model: "fixture")
        return CustomMeetingModel(connection: config, key: "", session: URLSession(configuration: session))
    }

    @MainActor
    func testPersistentChangesAndDisableMakeOldMatchesIneligible() throws {
        let suite = "memory-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
        let library = PersonalTranslationLibrary(location: file, defaults: defaults)
        let line = RepairLine(id: UUID(), original: stored.original, translated: "old", source: .english, target: .chinese)
        try library.remember(.init(original: stored.corrected, translated: stored.translated, warnings: []), for: line)
        let loaded = PersonalTranslationLibrary(location: file, defaults: defaults)
        let match = try XCTUnwrap(loaded.match(stored.original, source: .english, target: .chinese, preferences: .init()))
        XCTAssertTrue(loaded.isCurrent(match, original: stored.original, source: .english, target: .chinese))
        loaded.setEnabled(false)
        XCTAssertFalse(loaded.isCurrent(match, original: stored.original, source: .english, target: .chinese))
        XCTAssertFalse(PersonalTranslationLibrary(location: file, defaults: defaults).enabled)
        loaded.setEnabled(true)
        let changed = PersonalTranslationEntry(id: match.entry.id, source: .english, target: .chinese,
                                               original: stored.original, corrected: stored.corrected, translated: "new")
        try loaded.save(changed, replacing: match.entry)
        XCTAssertFalse(loaded.isCurrent(match, original: stored.original, source: .english, target: .chinese))
        XCTAssertThrowsError(try loaded.remove(match.entry))
        try loaded.remove(changed)
        XCTAssertTrue(PersonalTranslationLibrary(location: file, defaults: defaults).memory.entries.isEmpty)
    }

    @MainActor
    func testUnreadableOrExternallyChangedArchiveIsNotOverwritten() throws {
        let suite = "memory-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
        let before = PersonalTranslationLibrary(location: file, defaults: defaults)
        let invalid = Data("preserve unreadable archive".utf8)
        try invalid.write(to: file)
        XCTAssertThrowsError(try before.save(stored, replacing: nil))
        let after = PersonalTranslationLibrary(location: file, defaults: defaults)
        XCTAssertNotNil(after.storageError)
        XCTAssertThrowsError(try after.save(stored, replacing: nil))
        XCTAssertEqual(try Data(contentsOf: file), invalid)
    }

    @MainActor
    func testExactHitDoesNotContactProviderOrEnterTheNextContextAndComparisonBypasses() async throws {
        let suite = "memory-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
        let library = PersonalTranslationLibrary(location: file, defaults: defaults)
        try library.save(stored, replacing: nil)
        let pool = TextTranslationPool(client: model(), defaults: defaults, use: .live, personalLibrary: library)
        let comparison = TextTranslationPool(client: model(comparing: true), defaults: defaults, use: .live,
                                             comparing: true, personalLibrary: library)
        defer { pool.cancel(); comparison.cancel() }
        let local = try await pool.translate(stored.original, from: .english, to: .chinese, onPartial: { _ in XCTFail() })
        XCTAssertEqual(local, stored.translated)
        XCTAssertEqual(pool.memoryMatch?.isExact, true)
        XCTAssertEqual(pool.streamStatus, pool.memoryMatch?.label)
        let remote = try await pool.translate("Ordinary input", from: .english, to: .chinese)
        XCTAssertEqual(remote, "模型结果")
        XCTAssertNil(pool.memoryMatch)
        let actual = try await comparison.translate(stored.original, from: .english, to: .chinese)
        XCTAssertEqual(actual, "模型结果")
        XCTAssertNil(comparison.memoryMatch)
        library.setEnabled(false)
        do {
            _ = try await pool.translate(stored.original, from: .english, to: .chinese)
            XCTFail("The disabled memory should not hide the mock provider's rejection")
        } catch { XCTAssertNil(pool.memoryMatch) }
    }

    @MainActor
    func testTextToolUsesLocalMemoryBeforePromptingAndNeverOverridesExplicitTerms() async throws {
        let suite = "memory-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
        let library = PersonalTranslationLibrary(location: file, defaults: defaults)
        try library.save(stored, replacing: nil)
        let listener = TranslationViewModel(defaults: defaults)
        let workspace = TranslationWorkspace(listener: listener, defaults: defaults, personalLibrary: library)
        workspace.source = .english
        workspace.target = .chinese
        let result = try await workspace.translate(stored.original)
        XCTAssertEqual(result, stored.translated)
        XCTAssertTrue(workspace.personalMatch?.isExact == true)
        XCTAssertNil(workspace.disclosure)
        workspace.saveHistory = false
        workspace.input = stored.original
        XCTAssertNil(workspace.prepareDualText())
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while workspace.working && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(workspace.result, stored.translated)
        XCTAssertNil(workspace.disclosure)
        let glossary = VocabularyTerm(from: .english, to: .chinese, term: stored.original, equivalent: "术语优先")
        TranslationPreferences(terms: [glossary]).save(defaults)
        let pool = TextTranslationPool(client: model(), defaults: defaults, use: .dialogue, personalLibrary: library)
        defer { pool.cancel() }
        let exact = try await pool.translate(stored.original, from: .english, to: .chinese)
        XCTAssertEqual(exact, glossary.equivalent)
        XCTAssertNil(pool.memoryMatch)
    }
}
#endif
