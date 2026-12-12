import Foundation

/// A deliberate user choice, separate from temporary context, history,
/// credentials and model prompts. The archive contains no audio or embeddings.
struct PersonalTranslationEntry: Identifiable, Equatable, Sendable, Codable {
    let id: UUID
    let source: AppLanguage
    let target: AppLanguage
    let original: String
    let corrected: String
    let translated: String
    let updatedAt: Date

    init(id: UUID = UUID(), source: AppLanguage, target: AppLanguage, original: String,
         corrected: String, translated: String, updatedAt: Date = Date()) {
        self.id = id
        self.source = source
        self.target = target
        self.original = original.trimmingCharacters(in: .whitespacesAndNewlines)
        self.corrected = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        self.translated = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        self.updatedAt = updatedAt
    }

    var valid: Bool {
        source != target && updatedAt.timeIntervalSinceReferenceDate.isFinite &&
            [original, corrected, translated].allSatisfy {
                !$0.isEmpty && $0.count <= 4000 && $0.utf8.count <= 16_384 &&
                !$0.contains("⟦AL") && !$0.unicodeScalars.contains(where: { scalar in
                    CharacterSet.controlCharacters.contains(scalar) && !CharacterSet.newlines.contains(scalar) && scalar != "\t"
                })
            }
    }

    var direction: String { source.localizedName + " → " + target.localizedName }

    private enum CodingKeys: String, CodingKey { case id, source, target, original, corrected, translated, updatedAt }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        guard let source = AppLanguage(rawValue: try box.decode(String.self, forKey: .source)),
              let target = AppLanguage(rawValue: try box.decode(String.self, forKey: .target)) else {
            throw PipelineError.message("翻译记忆中有不支持的语种。")
        }
        try self.init(id: box.decode(UUID.self, forKey: .id), source: source, target: target,
                      original: box.decode(String.self, forKey: .original), corrected: box.decode(String.self, forKey: .corrected),
                      translated: box.decode(String.self, forKey: .translated), updatedAt: box.decode(Date.self, forKey: .updatedAt))
        guard valid else { throw PipelineError.message("翻译记忆中有无效或过长的内容。") }
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(source.rawValue, forKey: .source)
        try box.encode(target.rawValue, forKey: .target)
        try box.encode(original, forKey: .original)
        try box.encode(corrected, forKey: .corrected)
        try box.encode(translated, forKey: .translated)
        try box.encode(updatedAt, forKey: .updatedAt)
    }
}

struct PersonalTranslationMatch: Equatable, Sendable {
    let entry: PersonalTranslationEntry
    let query: String
    let isExact: Bool
    let canAdopt: Bool

    var replacement: String? { isExact && entry.corrected != query ? entry.corrected : nil }
    var label: String {
        if !isExact { return canAdopt ? "相近的个人记忆" : "个人记忆 · 仅供核对" }
        return replacement == nil ? "个人记忆 · 同句" : "个人记忆 · 已纠错"
    }

    init(entry: PersonalTranslationEntry, query: String, isExact: Bool) {
        self.entry = entry
        self.query = query
        let safe = Self.reusable(entry, for: query, exact: isExact)
        self.isExact = isExact && safe && (query == entry.original || query == entry.corrected)
        canAdopt = !isExact && safe &&
            PersonalTranslationMemory.suggestionKey(query) == PersonalTranslationMemory.suggestionKey(entry.corrected)
    }

    /// A correction of a number, time, ID or negation can be right once
    /// and dangerous the next time. Never replay it on a different fact.
    private static func reusable(_ item: PersonalTranslationEntry, for query: String, exact: Bool) -> Bool {
        guard !CaptionRepairPlan.changesProtectedFacts(query, item.corrected),
              CaptionRepairPlan.containsNegative(item.corrected) == CaptionRepairPlan.containsNegative(item.translated) else {
            return false
        }
        // A manual rewrite can be an entirely different request. Even an
        // exact recurrence of a long-ago input does not authorize a new intent.
        if exact, query != item.corrected {
            guard query.count <= 600, item.corrected.count <= 600 else { return false }
            func letters(_ text: String) -> String {
                text.lowercased().filter { $0.isLetter || $0.isNumber }
            }
            let before = letters(query), after = letters(item.corrected)
            guard !before.isEmpty, !after.isEmpty else { return false }
            let difference = before.difference(from: after)
            guard max(difference.insertions.count, difference.removals.count) <= max(1, min(18, before.count / 4)) else {
                return false
            }
        }
        let check = TranslationCheck(original: item.corrected, translated: item.translated,
                                     source: item.source, target: item.target)
        guard check?.concerns.isEmpty != false else { return false }
        // Keep every digit group, including embedded identifiers and leading
        // zeros that a normalized numeric comparison could otherwise lose.
        func digits(_ value: String) -> [String] {
            value.precomposedStringWithCompatibilityMapping.split { !$0.isNumber }.map(String.init)
        }
        let original = item.corrected.precomposedStringWithCompatibilityMapping
        let translated = item.translated.precomposedStringWithCompatibilityMapping
        let left = original.filter { "$€¥£₩₹".contains($0) }
        let right = translated.filter { "$€¥£₩₹".contains($0) }
        guard left.isEmpty || right.isEmpty || left == right else { return false }
        let negative = #"(?:[-−]\s*\p{Sc}?|\p{Sc}\s*[-−])\s*\d"#
        guard (original.range(of: negative, options: .regularExpression) != nil) ==
              (translated.range(of: negative, options: .regularExpression) != nil) else { return false }
        return digits(original) == digits(translated)
    }
}

struct PersonalTranslationMemory: Sendable {
    static let capacity = 1000
    static let byteLimit = 12 * 1024 * 1024
    private struct Key: Hashable, Sendable {
        let source: AppLanguage
        let target: AppLanguage
        let text: String
    }
    private struct Archive: Codable {
        let format: String
        let version: Int
        let entries: [PersonalTranslationEntry]
    }
    private(set) var entries: [PersonalTranslationEntry] = []
    private var exact: [Key: Int] = [:]
    private var similar: [Key: Int] = [:]
    private var spelling: [Key: [Int]] = [:]
    private var ids: Set<UUID> = []

    init() {}

    private init(_ entries: [PersonalTranslationEntry]) throws {
        for entry in entries { try insert(entry) }
    }

    /// Courtesy prefixes and surrounding punctuation can differ in a spoken
    /// request. No fuzzy edit-distance match ever changes words or numbers.
    static func suggestionKey(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, " 。.！!，,".contains(last) { text.removeLast() }
        for prefix in ["Please ", "please ", "Kindly ", "kindly ", "Could you ", "Would you ", "请问，", "請問，", "麻烦，", "麻煩，"] {
            if text.hasPrefix(prefix) { text.removeFirst(prefix.count); break }
        }
        for suffix in [", please", " please", "谢谢", "謝謝"] {
            if text.hasSuffix(suffix) { text.removeLast(suffix.count); break }
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A tightly bounded spelling comparison can show a reference even
    /// when a changed word makes adoption unsafe. Never search other pairs.
    private static func bucket(_ value: String) -> String? {
        guard (12...180).contains(value.count) else { return nil }
        return String(value.prefix(3)) + " " + String(value.suffix(3))
    }

    private func spellingReference(_ query: String, source: AppLanguage, target: AppLanguage) -> Int? {
        guard let bucket = Self.bucket(query),
              let candidates = spelling[Key(source: source, target: target, text: bucket)] else { return nil }
        for index in candidates.prefix(12) {
            let other = Self.suggestionKey(entries[index].corrected)
            guard abs(other.count - query.count) <= 1 else { continue }
            let edits = query.difference(from: other)
            if edits.insertions.count <= 1 && edits.removals.count <= 1 { return index }
        }
        return nil
    }

    private mutating func insert(_ entry: PersonalTranslationEntry) throws {
        guard entry.valid else { throw PipelineError.message("请检查语种与内容。每项应为 1 到 4000 字。") }
        guard entries.count < Self.capacity else { throw PipelineError.message("翻译记忆已达 1000 条上限，请先导出或整理。") }
        let keys = Set([entry.original, entry.corrected]).map { Key(source: entry.source, target: entry.target, text: $0) }
        guard !ids.contains(entry.id), keys.allSatisfy({ exact[$0] == nil }) else {
            throw PipelineError.message("这一语向的原文或修订已存在，请编辑已有记忆。")
        }
        let index = entries.count
        entries.append(entry)
        ids.insert(entry.id)
        if let bucket = Self.bucket(Self.suggestionKey(entry.corrected)) {
            spelling[Key(source: entry.source, target: entry.target, text: bucket), default: []].append(index)
        }
        for key in keys {
            exact[key] = index
            let text = Self.suggestionKey(key.text)
            guard text.count >= 4 else { continue }
            let nearby = Key(source: key.source, target: key.target, text: text)
            if similar[nearby] == nil { similar[nearby] = index }
        }
    }

    func match(_ raw: String, source: AppLanguage, target: AppLanguage,
               preferences: TranslationPreferences = .init()) -> PersonalTranslationMatch? {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entries.isEmpty, source != target, !query.isEmpty, query.count <= 4000 else { return nil }
        let key = Key(source: source, target: target, text: query)
        let direct = exact[key]
        let near = Self.suggestionKey(query)
        guard let index = direct ?? similar[Key(source: source, target: target, text: near)]
            ?? spellingReference(near, source: source, target: target) else { return nil }
        let entry = entries[index]
        let pair = LiveLanguagePair(source: source, target: target)
        guard preferences.matches(query, pair: pair).isEmpty,
              preferences.matches(entry.corrected, pair: pair).isEmpty else { return nil }
        return PersonalTranslationMatch(entry: entry, query: query, isExact: direct != nil)
    }

    func saving(_ entry: PersonalTranslationEntry) throws -> Self {
        try Self([entry] + entries.filter { $0.id != entry.id })
    }

    func removing(_ id: UUID) throws -> Self { try Self(entries.filter { $0.id != id }) }

    func merging(_ incoming: Self) throws -> Self {
        var combined = self
        for item in incoming.entries {
            guard !combined.ids.contains(item.id),
                  combined.exact[Key(source: item.source, target: item.target, text: item.original)] == nil,
                  combined.exact[Key(source: item.source, target: item.target, text: item.corrected)] == nil else { continue }
            try combined.insert(item)
        }
        return combined
    }

    func archive() throws -> Data {
        let data = try JSONEncoder().encode(Archive(format: "DuoWave.PersonalTranslation", version: 1, entries: entries))
        guard data.count <= Self.byteLimit else { throw PipelineError.message("翻译记忆超过 12 MB，请缩短或整理内容。") }
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= byteLimit else { throw PipelineError.message("请选择不超过 12 MB 的翻译记忆文件。") }
        guard let archive = try? JSONDecoder().decode(Archive.self, from: data),
              archive.format == "DuoWave.PersonalTranslation", archive.version == 1,
              archive.entries.count <= capacity else {
            throw PipelineError.message("无法读取翻译记忆，请检查文件格式和版本。")
        }
        return try Self(archive.entries)
    }
}
