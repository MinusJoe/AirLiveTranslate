import Foundation

/// CFBundleVersion may contain up to three numeric components, even after re-signing.
struct ReleaseNumber: Comparable, Sendable {
    private let values: [Int]
    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard text.utf8.count <= 32, (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(part) else { return nil }
            numbers.append(value)
        }
        values = numbers + Array(repeating: 0, count: 3 - numbers.count)
    }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.values.lexicographicallyPrecedes(rhs.values) }
}

struct AppRelease: Codable, Equatable, Sendable {
    let artifact: String
    let version: String
    let build: String
    let minimumIOS: String
    let bytes: Int64
    let sha256: String
    let downloadURL: URL
    let platform: String
    let architecture: String
    let signedForInstallation: Bool
    let notes: String?

    enum CodingKeys: String, CodingKey {
        case artifact, version, build, bytes, sha256, platform, architecture, notes
        case downloadURL = "download_url", minimumIOS = "minimum_ios", signedForInstallation = "signed_for_installation"
    }

    static func allows(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    func validate() throws {
        guard ["VoxTranslate-unsigned.ipa", "AirLiveTranslate-unsigned.ipa"].contains(artifact), platform == "iPhoneOS", architecture == "arm64", !signedForInstallation,
              Self.allows(downloadURL), bytes > 0, sha256.utf8.count == 64,
              sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              [version, build, minimumIOS].allSatisfy({ ReleaseNumber($0) != nil }) else {
            throw PipelineError.message("更新清单无效。请稍后重新检查。")
        }
    }

    func isNewer(than installedVersion: String, build installedBuild: String) throws -> Bool {
        guard let next = ReleaseNumber(version), let current = ReleaseNumber(installedVersion),
              let nextBuild = ReleaseNumber(build), let currentBuild = ReleaseNumber(installedBuild) else {
            throw PipelineError.message("无法比较安装版本和发布版本。")
        }
        return next > current || (next == current && nextBuild > currentBuild)
    }

    func supports(os: String) -> Bool {
        guard let current = ReleaseNumber(os), let minimum = ReleaseNumber(minimumIOS) else { return false }
        return current >= minimum
    }
    var displayVersion: String { "\(version)（\(build)）" }
    var filename: String { "VoxTranslate-\(version)-build\(build)-unsigned.ipa" }
}
