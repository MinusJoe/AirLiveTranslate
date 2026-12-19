import Foundation
import XCTest
#if os(iOS)
import Combine
#endif
@testable import AirPodsTranslator

private func manifestData(_ changes: [String: Any] = [:]) throws -> Data {
    var fields: [String: Any] = [
        "version": "0.1.16", "build": "22", "minimum_ios": "26.0",
        "artifact": "AirLiveTranslate-unsigned.ipa", "platform": "iPhoneOS", "architecture": "arm64",
        "signed_for_installation": false, "bytes": 3,
        "sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        "download_url": "https://updates.example.com/v0.1.16-build22/AirLiveTranslate-unsigned.ipa"
    ]
    fields.merge(changes) { _, new in new }
    return try JSONSerialization.data(withJSONObject: fields)
}

final class AppReleaseTests: XCTestCase {
    func testNumericVersionsAndRebuildsRespectInstallationAndSystemVersion() throws {
        let r = try JSONDecoder().decode(AppRelease.self, from: manifestData())
        try r.validate()
        XCTAssertEqual(r.filename, "VoxTranslate-0.1.16-build22-unsigned.ipa")
        XCTAssertTrue(try r.isNewer(than: "0.1.9", build: "99"))
        XCTAssertTrue(try r.isNewer(than: "0.1.16", build: "21.9"))
        XCTAssertFalse(try r.isNewer(than: "0.1.16", build: "22.0"))
        XCTAssertFalse(try r.isNewer(than: "0.2", build: "1"))
        XCTAssertTrue(r.supports(os: "26.0.1"))
        XCTAssertFalse(r.supports(os: "25.9"))
        XCTAssertThrowsError(try r.isNewer(than: "", build: "1"))
    }

    func testInvalidManifestIsRejectedBeforeFetchingAnIPA() throws {
        let invalid: [[String: Any]] = [
            ["version": "../2"], ["build": "2..1"], ["minimum_ios": ""], ["bytes": 0],
            ["sha256": String(repeating: "z", count: 64)], ["artifact": "../unknown.ipa"],
            ["platform": "iPhoneSimulator"], ["signed_for_installation": true],
            ["download_url": "http://updates.example.com/x.ipa"], ["download_url": "https://user:pw@updates.example.com/x.ipa"]
        ]
        for change in invalid {
            XCTAssertThrowsError(try JSONDecoder().decode(AppRelease.self, from: manifestData(change)).validate(), "\(change.keys)")
        }
    }

    #if os(iOS)
    func testRenamedAppVerifiesAndReusesLegacyDownload() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = UpdateFileCache(root: directory)
        let release = try JSONDecoder().decode(AppRelease.self, from: manifestData())
        let current = cache.file(for: release)
        let old = current.deletingLastPathComponent().appendingPathComponent("AirLive-0.1.16-build22-unsigned.ipa")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("bad".utf8).write(to: old)
        let invalid = try await cache.reusable(release)
        XCTAssertNil(invalid)
        try Data("abc".utf8).write(to: old)
        XCTAssertTrue(cache.contains(release))
        let migrated = try await cache.reusable(release)
        XCTAssertEqual(migrated, current)
        XCTAssertEqual(try Data(contentsOf: current), Data("abc".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))

        let previous = current.deletingLastPathComponent().appendingPathComponent("DuoWave-0.1.16-build22-unsigned.ipa")
        try FileManager.default.moveItem(at: current, to: previous)
        XCTAssertTrue(cache.contains(release))
        let renamed = try await cache.reusable(release)
        XCTAssertEqual(renamed, current)
        XCTAssertEqual(try Data(contentsOf: current), Data("abc".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: previous.path))
        try Data("abc".utf8).write(to: previous)
        try await cache.discard(release)
        XCTAssertFalse(cache.contains(release))
    }

    func testOnlyMatchingFileCanBeExportedAndReused() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = UpdateFileCache(root: folder.appendingPathComponent("cache"))
        let r = try JSONDecoder().decode(AppRelease.self, from: manifestData())
        let staged = folder.appendingPathComponent("incoming")
        for wrong in ["ab", "xyz"] {
            try Data(wrong.utf8).write(to: staged)
            do {
                _ = try await cache.store(staged, release: r)
                XCTFail("Expected integrity failure")
            } catch is PipelineError {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: cache.file(for: r).path))
        }
        try Data("abc".utf8).write(to: staged)
        let ready = try await cache.store(staged, release: r)
        XCTAssertEqual(ready.pathExtension, "ipa")
        let verified = try await cache.reusable(r)
        XCTAssertEqual(verified, ready)
        try Data("bad".utf8).write(to: ready)
        let corrupt = try await cache.reusable(r)
        XCTAssertNil(corrupt)
    }

    @MainActor
    func testInAppCheckOffersOnceAndManualCheckStillShowsRelease() async throws {
        let suite = "AirLiveUpdate." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockReleaseProtocol.self]
        let updates = AppUpdates(defaults: defaults, configuration: config)
        await updates.check(manual: false)
        XCTAssertNil(updates.notice)
        XCTAssertEqual(updates.release?.version, "999.0")
        XCTAssertTrue(updates.takeAutomaticOffer())
        XCTAssertFalse(updates.takeAutomaticOffer())
        await updates.check(manual: true)
        XCTAssertEqual(updates.release?.build, "22")
        XCTAssertFalse(updates.takeAutomaticOffer())
    }

    @MainActor
    func testDownloadCanBeCancelledRetriedAndHandedOffAsALocalIPA() async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer { defaults.removePersistentDomain(forName: id); try? FileManager.default.removeItem(at: dir) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockReleaseProtocol.self]
        let updates = AppUpdates(defaults: defaults, cache: UpdateFileCache(root: dir), configuration: config)
        await updates.check(manual: true)
        updates.download()
        updates.cancel()
        if case .idle = updates.transfer {} else { XCTFail("Cancel must restore the idle action") }
        let done = expectation(description: "verified local IPA")
        let observation = updates.$transfer.sink { phase in
            switch phase {
            case .ready: done.fulfill()
            case .failed(let reason): XCTFail(reason); done.fulfill()
            default: break
            }
        }
        updates.download()
        await fulfillment(of: [done], timeout: 8)
        observation.cancel()
        guard case .ready(let url) = updates.transfer else { return XCTFail("No exportable file") }
        XCTAssertTrue(url.isFileURL && updates.canExport(url))
        XCTAssertEqual(try Data(contentsOf: url), Data("abc".utf8))
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(updates.canExport(url))
    }
    #endif
}

#if os(iOS)
private final class MockReleaseProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let data = url.pathExtension == "ipa" ? Data("abc".utf8) : try manifestData(["version": "999.0"])
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
#endif
