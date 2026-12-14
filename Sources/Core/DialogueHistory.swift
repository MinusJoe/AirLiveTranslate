import Foundation

/// Text-only durable representation. No audio buffers, embeddings, prompts
/// containing provider credentials, user questions or online settings.
struct SavedDialogue: Identifiable, Codable, Equatable, Sendable {
    struct Turn: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        let time: Date
        let speaker: String
        let original: String
        let translation: String
        let source: String?
        let target: String?
        let home: String

        init(_ line: MeetingLine) {
            id = line.id
            time = line.time
            speaker = line.participant ?? (line.isIncoming ? "对方" : "我")
            original = line.original
            translation = line.translated
            source = line.sourceLanguage?.rawValue
            target = line.targetLanguage?.rawValue
            home = line.homeLanguage.rawValue
        }

        var primary: String {
            source == home || translation.isEmpty ? original : translation
        }

        var direction: String? {
            guard let source, let from = AppLanguage(rawValue: source) else { return nil }
            guard let target, let to = AppLanguage(rawValue: target), to != from,
                  !translation.isEmpty else { return from.localizedName }
            return from.localizedName + " → " + to.localizedName
        }

        func matches(_ text: String) -> Bool {
            [original, translation, speaker, direction ?? ""].contains { $0.localizedCaseInsensitiveContains(text) }
        }
    }

    let id: UUID
    let started: Date
    let turns: [Turn]
    let omitted: Int

    init?(_ minutes: MeetingMinutes) {
        guard let start = minutes.lines.first?.time else { return nil }
        let lines = minutes.lines.filter {
            !$0.replacedInReading && !$0.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !lines.isEmpty else { return nil }
        id = minutes.id
        started = start
        turns = lines.map(Turn.init)
        omitted = minutes.omitted
    }

    func preview(matching query: String) -> String? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return turns.first?.primary }
        guard let turn = turns.first(where: { $0.matches(term) }) else { return nil }
        if turn.original.localizedCaseInsensitiveContains(term) { return turn.original }
        if turn.translation.localizedCaseInsensitiveContains(term) { return turn.translation }
        return turn.primary
    }
}

/// One atomic file per conversation. The serial worker is independent of
/// the microphone, recognition actors and the ordinary translation journal.
actor DialogueHistoryFiles {
    struct Listing: Sendable {
        var items: [SavedDialogue] = []
        var unreadable: Set<UUID> = []
    }

    private let folder: URL
    init(folder: URL) { self.folder = folder }

    private func file(_ id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    private func missing(_ error: Error) -> Bool {
        guard let cocoa = error as? CocoaError else { return false }
        return cocoa.code == .fileReadNoSuchFile || cocoa.code == .fileNoSuchFile
    }

    func load() throws -> Listing {
        var listing = Listing()
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                options: .skipsHiddenFiles)
        } catch {
            if missing(error) { return listing }
            throw error
        }
        for url in files where url.pathExtension == "json" {
            try Task.checkCancellation()
            guard let key = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  url.lastPathComponent == file(key).lastPathComponent else { continue }
            do {
                let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard properties.isRegularFile == true, properties.isSymbolicLink != true else { continue }
                let entry = try JSONDecoder().decode(SavedDialogue.self, from: Data(contentsOf: url))
                guard entry.id == key, !entry.turns.isEmpty,
                      Set(entry.turns.map(\.id)).count == entry.turns.count else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                listing.items.append(entry)
            } catch { listing.unreadable.insert(key) }
        }
        return listing
    }

    func write(_ minutes: MeetingMinutes) throws -> SavedDialogue? {
        guard let record = SavedDialogue(minutes) else { return nil }
        let bytes = try JSONEncoder().encode(record)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        let options: Data.WritingOptions = [.atomic, .completeFileProtection]
        #else
        let options: Data.WritingOptions = [.atomic]
        #endif
        try bytes.write(to: file(record.id), options: options)
        return record
    }

    /// Never enumerate or recursively remove the parent directory. Limit
    /// deletion to the exact session IDs shown at confirmation time.
    func remove(_ ids: Set<UUID>) -> Set<UUID> {
        var removed = Set<UUID>()
        for key in ids {
            do {
                let url = file(key)
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                try FileManager.default.removeItem(at: url)
                removed.insert(key)
            } catch {
                if missing(error) { removed.insert(key) }
            }
        }
        return removed
    }
}
