import Foundation
import Combine

/// User-entered trip details and ledger entries never enter the translation journal.
enum PrivateTravelFiles {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DuoWave/TravelCards", isDirectory: true)
    }

    static func itinerary(_ code: String) -> URL {
        let id = TravelDestination.places.first { $0.id == code }?.id ?? "trip"
        return directory.appendingPathComponent(id + ".json")
    }

    static func read<T: Decodable>(_ type: T.Type, at url: URL, limit: Int = 64_000) throws -> T? {
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, let size = values.fileSize, size <= limit else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let data = try Data(contentsOf: url)
            guard data.count <= limit else { throw CocoaError(.fileReadCorruptFile) }
            return try JSONDecoder().decode(type, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    static func write<T: Encodable>(_ item: T, at url: URL, limit: Int = 64_000) throws {
        let bytes = try JSONEncoder().encode(item)
        guard bytes.count <= limit else { throw PipelineError.message("内容过长，请精简后再保存。") }
        var folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try bytes.write(to: url, options: [.atomic, .completeFileProtection])
    }
}

@MainActor
final class TripLedger: ObservableObject {
    @Published private(set) var entries: [TripExpense] = []
    @Published private(set) var readable = false
    private let location: URL
    private let limit = 8_000_000

    init(location: URL = PrivateTravelFiles.directory.appendingPathComponent("expenses-v1.json")) {
        self.location = location
    }

    func load() {
        do {
            let saved = try PrivateTravelFiles.read([TripExpense].self, at: location, limit: limit) ?? []
            guard saved.allSatisfy(\.valid), Set(saved.map(\.id)).count == saved.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            entries = saved
            readable = true
        } catch {
            readable = false
            entries = []
        }
    }

    func save(_ entry: TripExpense, replacing original: TripExpense?) throws {
        guard entry.valid else { throw PipelineError.message("请核对金额和备注。") }
        var next = entries
        if let original {
            guard let index = next.firstIndex(of: original), original.id == entry.id else { throw stale }
            next[index] = entry
        } else {
            guard !next.contains(where: { $0.id == entry.id }) else { throw stale }
            next.append(entry)
        }
        try commit(next)
    }

    func delete(_ entry: TripExpense) throws {
        guard entries.contains(entry) else { throw stale }
        try commit(entries.filter { $0.id != entry.id })
    }

    private var stale: PipelineError { .message("账本已更改，请返回重新打开。") }

    private func commit(_ next: [TripExpense]) throws {
        guard readable else { throw stale }
        do {
            let disk = try PrivateTravelFiles.read([TripExpense].self, at: location, limit: limit) ?? []
            guard disk == entries else { throw stale }
            try PrivateTravelFiles.write(next, at: location, limit: limit)
            entries = next
        } catch {
            throw PipelineError.message("保存失败，请重新打开账本后再试。")
        }
    }
}
