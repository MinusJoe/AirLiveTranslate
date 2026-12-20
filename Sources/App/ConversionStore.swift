import Foundation
import Combine

/// The request has no parameters. No transcript, selected currency, amount,
/// location, application credentials or cookie goes to the reference service.
private final class ReferenceRateClient: NSObject, URLSessionTaskDelegate {
    static func ecb() async throws -> Data {
        try await load("https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")
    }

    static func worldwide() async throws -> Data {
        try await load("https://api.frankfurter.dev/v2/rates")
    }

    private static func load(_ endpoint: String) async throws -> Data {
        guard let url = URL(string: endpoint) else {
            throw URLError(.badURL)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration, delegate: ReferenceRateClient(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == url, response.expectedContentLength <= Int64(ECBReferenceReader.maximumBytes) else {
            throw URLError(.badServerResponse)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < ECBReferenceReader.maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class ConversionStore: ObservableObject {
    static let shared = ConversionStore()
    private static let storage = "duowave.conversions.v1"
    private let defaults: UserDefaults
    private let request: @Sendable () async throws -> Data
    @Published private(set) var book: ReferenceRateBook {
        didSet {
            revision = UUID()
            if let data = try? JSONEncoder().encode(book) { defaults.set(data, forKey: Self.storage) }
        }
    }
    private(set) var revision = UUID()
    @Published private(set) var refreshing = false
    @Published private(set) var notice = ""

    init(defaults: UserDefaults = .standard,
         request: @escaping @Sendable () async throws -> Data = { try await ReferenceRateClient.ecb() }) {
        self.defaults = defaults
        self.request = request
        if let data = defaults.data(forKey: Self.storage),
           let saved = try? JSONDecoder().decode(ReferenceRateBook.self, from: data),
           ReferenceCurrency.codes.contains(saved.target) {
            book = saved
        } else { book = ReferenceRateBook() }
    }

    var targetCode: String { book.target }
    var manualSources: [String] { ReferenceCurrency.choices.filter { book.manual(from: $0) != nil } }
    var lastUpdated: Date? {
        (manualSources.compactMap { book.manual(from: $0)?.entered } + [book.table?.fetched].compactMap { $0 }).max()
    }
    var hasUsableRates: Bool {
        ReferenceCurrency.codes.contains { $0 != targetCode && hasRate(for: $0) }
    }
    func hasRate(for code: String) -> Bool { book.hasRate(for: code.uppercased()) }
    var offlineStatus: String {
        if hasUsableRates { return "已缓存 · 可离线换算至 " + targetCode }
        if let table = book.table, !ReferenceRateBook.fresh(table.day, at: Date()) { return "汇率已过期，请更新或手动填写" }
        if !manualSources.isEmpty { return "手动汇率已过期" }
        return book.table == nil ? "尚无离线汇率" : "参考表不含 \(targetCode)，请手动填写"
    }

    func selectTarget(_ code: String) {
        guard ReferenceCurrency.codes.contains(code), targetCode != code else { return }
        book.target = code
        notice = ""
    }

    func setEnabled(_ value: Bool, for key: WritableKeyPath<ReferenceRateBook, Bool>) { book[keyPath: key] = value }

    func setManual(_ value: String, from code: String) throws {
        try book.setManual(value, from: code)
        notice = ""
    }
    func removeManual(from code: String) { book.removeManual(from: code) }

    /// Called only by a user action in conversion settings or travel preparation.
    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        notice = ""
        do {
            try Task.checkCancellation()
            let data = try await request()
            try Task.checkCancellation()
            let reader = Task.detached(priority: .utility) { try ECBReferenceReader.read(data) }
            let table = try await withTaskCancellationHandler { try await reader.value } onCancel: { reader.cancel() }
            try Task.checkCancellation()
            guard book.table.map({ table.day >= $0.day }) ?? true else {
                notice = "本机已有更新的汇率，继续使用原表。"
                return
            }
            book.table = table
            notice = table.perEuro[targetCode] == nil ? "已缓存公开表。\(targetCode) 需手动填写汇率。" : "欧洲央行参考汇率已缓存。"
        } catch {
            guard !Task.isCancelled else { return }
            if error is PipelineError { notice = error.localizedDescription }
            else {
                let offline = (error as? URLError)?.code == .notConnectedToInternet
                notice = (offline ? "当前离线。" : "汇率下载失败。") + offlineStatus
            }
        }
    }
}

/// Independent of the selected caption currency. No automatic network request on tab changes.
@MainActor
final class TravelRateStore: ObservableObject {
    private static let key = "travel.rates.frankfurter.v1"
    private let defaults: UserDefaults
    private let request: @Sendable () async throws -> Data
    @Published private(set) var table: TravelRates
    @Published private(set) var loading = false
    @Published private(set) var notice = ""

    init(defaults: UserDefaults = .standard,
         request: @escaping @Sendable () async throws -> Data = { try await ReferenceRateClient.worldwide() }) {
        self.defaults = defaults
        self.request = request
        table = defaults.data(forKey: Self.key).flatMap { try? TravelRates.read($0) } ?? TravelRates()
    }

    func refresh(allowed: @MainActor () -> Bool) async {
        guard allowed(), !loading else { return }
        loading = true
        notice = ""
        defer { loading = false }
        do {
            try Task.checkCancellation()
            let data = try await request()
            try Task.checkCancellation()
            let next = try TravelRates.read(data)
            guard allowed(), !Task.isCancelled else { return }
            guard next.canReplace(table) else {
                notice = "汇率表过期或不完整，保留原表。"
                return
            }
            defaults.set(data, forKey: Self.key)
            table = next
        } catch {
            guard !Task.isCancelled, allowed() else { return }
            notice = "更新失败，请检查网络后重试。"
        }
    }
}
