import Combine
import CryptoKit
import Foundation

private class UpdateRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(AppRelease.allows(request.url) ? request : nil)
    }
}

/// A URLSession download file must be moved before didFinishDownloadingTo returns.
/// All three callbacks run on the session's serial delegate queue.
private final class IPAReceiver: UpdateRedirects, URLSessionDownloadDelegate, @unchecked Sendable {
    let release: AppRelease
    let progress: @Sendable (Double) -> Void
    let finished: @Sendable (Result<URL, Error>) -> Void
    private var result: Result<URL, Error>?
    private var lastPercent = -1

    init(_ release: AppRelease, progress: @escaping @Sendable (Double) -> Void,
         finished: @escaping @Sendable (Result<URL, Error>) -> Void) {
        self.release = release
        self.progress = progress
        self.finished = finished
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten <= release.bytes else {
            result = .failure(PipelineError.message("下载大小超出发布清单，请重新检查更新。"))
            downloadTask.cancel()
            return
        }
        let fraction = Double(totalBytesWritten) / Double(release.bytes)
        let percent = Int(fraction * 100)
        if percent > lastPercent { lastPercent = percent; progress(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard result == nil else { return }
        result = Result {
            guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200,
                  AppRelease.allows(response.url) else { throw PipelineError.message("无法下载此版本的 IPA，请稍后重试。") }
            let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".part")
            try FileManager.default.moveItem(at: location, to: staged)
            return staged
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        if case .failure(let validationError) = result { finished(.failure(validationError)) }
        else if let error {
            if case .success(let file) = result { try? FileManager.default.removeItem(at: file) }
            finished(.failure(error))
        } else { finished(result ?? .failure(PipelineError.message("下载未完成，请重试。"))) }
    }
}

actor UpdateFileCache {
    nonisolated let root: URL
    init(root: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AirLiveUpdates", isDirectory: true)) { self.root = root }

    nonisolated func file(for release: AppRelease) -> URL {
        root.appendingPathComponent(release.sha256, isDirectory: true).appendingPathComponent(release.filename)
    }

    // Keep downloads made before the display name changed. Existence alone
    // never makes a file shareable: reusable() still verifies its bytes.
    private nonisolated func candidates(for release: AppRelease) -> [URL] {
        let current = file(for: release)
        let folder = current.deletingLastPathComponent()
        return [current] + ["DuoWave", "AirLive"].map { name in
            folder.appendingPathComponent("\(name)-\(release.version)-build\(release.build)-unsigned.ipa")
        }
    }

    nonisolated func contains(_ release: AppRelease) -> Bool {
        guard (try? release.validate()) != nil else { return false }
        return candidates(for: release).contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func matches(_ file: URL, _ release: AppRelease) throws -> Bool {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        var bytesRead: Int64 = 0
        while let block = try input.read(upToCount: 256 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            bytesRead += Int64(block.count)
            guard bytesRead <= release.bytes else { return false }
            hash.update(data: block)
        }
        guard bytesRead == release.bytes else { return false }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == release.sha256
    }

    func reusable(_ release: AppRelease) throws -> URL? {
        try release.validate()
        let url = file(for: release)
        for candidate in candidates(for: release) where FileManager.default.fileExists(atPath: candidate.path) {
            if try matches(candidate, release) {
                try Task.checkCancellation()
                if candidate != url { try FileManager.default.moveItem(at: candidate, to: url) }
                return url
            }
            try FileManager.default.removeItem(at: candidate)
        }
        return nil
    }

    func store(_ staged: URL, release: AppRelease) throws -> URL {
        try release.validate()
        guard try matches(staged, release) else { throw PipelineError.message("IPA 大小或 SHA-256 校验失败，请重新下载。") }
        try Task.checkCancellation()
        let url = file(for: release)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: staged, to: url)
        return url
    }

    func discard(_ release: AppRelease) throws {
        try release.validate()
        let url = file(for: release)
        for candidate in candidates(for: release) where FileManager.default.fileExists(atPath: candidate.path) {
            try FileManager.default.removeItem(at: candidate)
        }
        let directory = url.deletingLastPathComponent()
        if (try? FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty) == true {
            try FileManager.default.removeItem(at: directory)
        }
    }
}

@MainActor
final class AppUpdates: ObservableObject {
    enum Transfer {
        case idle, downloading(Double), verifying, ready(URL), failed(String)
        var busy: Bool {
            switch self { case .downloading, .verifying: return true; default: return false }
        }
    }
    @Published private(set) var release: AppRelease?
    @Published private(set) var transfer: Transfer = .idle
    @Published private(set) var checking = false
    @Published private(set) var notice: String?
    let installedVersion: String
    let installedBuild: String
    let osVersion: String
    private let feed: URL?
    private let defaults: UserDefaults
    private let cache: UpdateFileCache
    private let configuration: URLSessionConfiguration
    private var nextAutomaticCheck = Date.distantPast
    private var checkTask: Task<Void, Never>?
    private var session: URLSession?
    private var fileTask: Task<Void, Never>?
    private var operation: UUID?
    private let cachedReleaseKey = "updates.verifiedManifest"
    var hasCachedIPA: Bool {
        guard let release else { return false }
        return cache.contains(release)
    }

    init(bundle: Bundle = .main, defaults: UserDefaults = .standard, cache: UpdateFileCache = UpdateFileCache(),
         configuration: URLSessionConfiguration = .ephemeral) {
        self.defaults = defaults
        self.cache = cache
        self.configuration = configuration
        installedVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        installedBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        feed = (bundle.object(forInfoDictionaryKey: "AirLiveUpdateFeedURL") as? String).flatMap(URL.init(string:))
        let os = ProcessInfo.processInfo.operatingSystemVersion
        osVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        if let data = defaults.data(forKey: cachedReleaseKey), let saved = try? JSONDecoder().decode(AppRelease.self, from: data),
           (try? saved.validate()) != nil, let newer = try? saved.isNewer(than: installedVersion, build: installedBuild) {
            if newer {
                if cache.contains(saved) { release = saved }
            } else {
                defaults.removeObject(forKey: cachedReleaseKey)
                Task { try? await cache.discard(saved) }
            }
        }
    }

    func check(manual: Bool) async {
        if let checkTask { await checkTask.value; return }
        guard !transfer.busy else { return }
        if !manual, Date() < nextAutomaticCheck { return }
        checking = true
        notice = nil
        let task = Task { await self.fetchRelease() }
        checkTask = task
        await task.value
    }

    private func fetchRelease() async {
        defer { checking = false; checkTask = nil }
        do {
            guard let feed, AppRelease.allows(feed) else { throw PipelineError.message("未配置 HTTPS 更新地址。") }
            var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("application/json, application/octet-stream", forHTTPHeaderField: "Accept")
            let client = URLSession(configuration: configuration, delegate: UpdateRedirects(), delegateQueue: nil)
            defer { client.finishTasksAndInvalidate() }
            let (data, result) = try await client.data(for: request)
            guard let response = result as? HTTPURLResponse, AppRelease.allows(response.url) else {
                throw PipelineError.message("更新服务返回了无效响应。")
            }
            if response.statusCode == 404 {
                setRelease(nil)
                notice = "暂未发布在线更新。"
            } else {
                guard response.statusCode == 200, data.count <= 128 * 1024 else {
                    throw PipelineError.message("更新服务暂不可用（HTTP \(response.statusCode)）。")
                }
                let latest = try JSONDecoder().decode(AppRelease.self, from: data)
                try latest.validate()
                if try latest.isNewer(than: installedVersion, build: installedBuild) { setRelease(latest) }
                else { setRelease(nil); notice = "已是最新版本。" }
            }
            nextAutomaticCheck = Date().addingTimeInterval(6 * 3600)
        } catch {
            nextAutomaticCheck = Date().addingTimeInterval(10 * 60)
            notice = "检查更新失败。\(error.localizedDescription)"
        }
    }

    private func setRelease(_ latest: AppRelease?) {
        if release?.sha256 != latest?.sha256 { transfer = .idle }
        release = latest
    }

    func takeAutomaticOffer() -> Bool {
        guard let release, notice == nil, release.supports(os: osVersion), !transfer.busy else { return false }
        let now = Date()
        if defaults.string(forKey: "updates.promptedSHA") == release.sha256,
           let shown = defaults.object(forKey: "updates.promptedAt") as? Date, now.timeIntervalSince(shown) < 24 * 3600 { return false }
        defaults.set(release.sha256, forKey: "updates.promptedSHA")
        defaults.set(now, forKey: "updates.promptedAt")
        return true
    }

    func download() {
        guard let release, release.supports(os: osVersion), !checking, !transfer.busy else { return }
        let token = UUID()
        operation = token
        transfer = .verifying
        fileTask = Task {
            do {
                if let existing = try await cache.reusable(release) {
                    if operation == token { markReady(existing, release: release) }
                    return
                }
                try Task.checkCancellation()
                guard operation == token else { return }
                transfer = .downloading(0)
                let receiver = IPAReceiver(release) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.operation == token, case .downloading(let old) = self.transfer, fraction > old else { return }
                        self.transfer = .downloading(fraction)
                    }
                } finished: { [weak self] result in
                    Task { @MainActor in
                        guard let self, self.operation == token else {
                            if case .success(let staged) = result { try? FileManager.default.removeItem(at: staged) }
                            return
                        }
                        self.finishDownload(result, release: release, token: token)
                    }
                }
                let connection = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
                session = connection
                connection.downloadTask(with: release.downloadURL).resume()
            } catch { if operation == token { transfer = .failed(error.localizedDescription) } }
        }
    }

    private func finishDownload(_ result: Result<URL, Error>, release: AppRelease, token: UUID) {
        session = nil
        switch result {
        case .failure(let error): transfer = .failed(error.localizedDescription)
        case .success(let staged):
            transfer = .verifying
            fileTask = Task {
                defer { try? FileManager.default.removeItem(at: staged) }
                do {
                    let file = try await cache.store(staged, release: release)
                    if operation == token { markReady(file, release: release) }
                } catch { if operation == token { transfer = .failed(error.localizedDescription) } }
            }
        }
    }

    private func markReady(_ file: URL, release: AppRelease) {
        let previous = defaults.data(forKey: cachedReleaseKey).flatMap { try? JSONDecoder().decode(AppRelease.self, from: $0) }
        if let data = try? JSONEncoder().encode(release) { defaults.set(data, forKey: cachedReleaseKey) }
        if let previous, previous.sha256 != release.sha256 {
            Task { try? await cache.discard(previous) }
        }
        transfer = .ready(file)
    }

    func cancel() {
        operation = nil
        session?.invalidateAndCancel()
        session = nil
        fileTask?.cancel()
        fileTask = nil
        transfer = .idle
    }

    func canExport(_ file: URL) -> Bool {
        guard case .ready(let current) = transfer, current == file, let release else { return false }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
           (attrs[.size] as? NSNumber)?.int64Value == release.bytes { return true }
        transfer = .failed("缓存的 IPA 已失效，请重新下载。")
        return false
    }
}
