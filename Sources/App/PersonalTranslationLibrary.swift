import Foundation
import Combine

@MainActor
final class PersonalTranslationLibrary: ObservableObject {
    static let shared = PersonalTranslationLibrary(
        location: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DuoWave/PersonalTranslationMemory", isDirectory: true)
            .appendingPathComponent("entries.json"), defaults: .standard
    )
    private static let enabledKey = "translation.personalMemory.enabled"
    private let location: URL
    private let defaults: UserDefaults
    @Published private(set) var memory = PersonalTranslationMemory()
    @Published private(set) var enabled: Bool
    @Published private(set) var storageError: String?
    private var loaded: Data?

    init(location: URL, defaults: UserDefaults) {
        self.location = location
        self.defaults = defaults
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        reload()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: Self.enabledKey)
    }

    private func read() throws -> Data? {
        do {
            let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, size <= PersonalTranslationMemory.byteLimit else { throw PipelineError.message("文件过大。") }
            return try Data(contentsOf: location)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    func reload() {
        do {
            let bytes = try read()
            let restored = try bytes.map(PersonalTranslationMemory.decode) ?? PersonalTranslationMemory()
            loaded = bytes
            memory = restored
            storageError = nil
        } catch {
            // Keep the original file intact. An unreadable archive is not
            // an empty archive, even after relaunch or while iOS is locked.
            storageError = "暂时无法读取个人记忆，原文件已保留。请解锁设备并重试。"
        }
    }

    private func commit(_ next: PersonalTranslationMemory) throws {
        if let storageError { throw PipelineError.message(storageError) }
        let bytes = try next.archive()
        do {
            guard try read() == loaded else {
                throw PipelineError.message("翻译记忆已在别处更改。")
            }
        } catch {
            storageError = "记忆文件有变动或无法读取，未覆盖原文件。请重新载入。"
            throw PipelineError.message("记忆文件不可用，请重新载入。")
        }
        var folder = location.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if folder.lastPathComponent == "PersonalTranslationMemory" {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        }
        try bytes.write(to: location, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        loaded = bytes
        memory = next
    }

    func match(_ text: String, source: AppLanguage, target: AppLanguage,
               preferences: TranslationPreferences) -> PersonalTranslationMatch? {
        guard enabled, storageError == nil else { return nil }
        return memory.match(text, source: source, target: target, preferences: preferences)
    }

    func isCurrent(_ match: PersonalTranslationMatch, original: String, source: AppLanguage, target: AppLanguage) -> Bool {
        self.match(original, source: source, target: target, preferences: .load(defaults)) == match
    }

    func existing(_ line: RepairLine) -> PersonalTranslationEntry? {
        guard let item = memory.match(line.original, source: line.source, target: line.target),
              item.query == item.entry.original || item.query == item.entry.corrected else { return nil }
        return item.entry
    }

    func remember(_ candidate: CaptionRepairCandidate, for line: RepairLine) throws {
        let old = existing(line)
        let entry = PersonalTranslationEntry(id: old?.id ?? UUID(), source: line.source, target: line.target,
                                             original: old?.original ?? line.original, corrected: candidate.original,
                                             translated: candidate.translated)
        try save(entry, replacing: old)
    }

    func save(_ entry: PersonalTranslationEntry, replacing old: PersonalTranslationEntry?) throws {
        guard memory.entries.first(where: { $0.id == entry.id }) == old else {
            throw PipelineError.message("记忆已变化，请重新打开。")
        }
        try commit(memory.saving(entry))
    }

    func remove(_ entry: PersonalTranslationEntry) throws {
        guard memory.entries.contains(entry) else { throw PipelineError.message("记忆已变化，请刷新。") }
        try commit(memory.removing(entry.id))
    }

    func importEntries(_ incoming: PersonalTranslationMemory) throws -> Int {
        let next = try memory.merging(incoming)
        let added = next.entries.count - memory.entries.count
        if added > 0 { try commit(next) }
        return added
    }
}
