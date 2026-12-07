import Foundation
import Observation
import LowtideCore

/// 下載並快取每日批次產生的 JSON；自選、最近看過與正在看的股票另外抓證交所即時價。
@MainActor
@Observable
final class MarketStore {
    static let defaultBaseURL = "https://raw.githubusercontent.com/james101511/lowtide/main/data"
    static let baseURLKey = "dataBaseURL"

    private(set) var snapshot: MarketSnapshot?
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var lastRefresh: Date?
    private var byCode: [String: StockSummary] = [:]
    private var details: [String: StockDetail] = [:]
    /// 每日批次的原始資料（沒有套用即時價）。
    private var baseByCode: [String: StockSummary] = [:]
    private var indexByCode: [String: Int] = [:]
    private(set) var stocks: [StockSummary] = []
    /// 即時價：只保留比批次資料新或同一天的。
    private(set) var liveQuotes: [String: LiveQuote] = [:]

    var baseURLString: String {
        get { UserDefaults.standard.string(forKey: Self.baseURLKey) ?? Self.defaultBaseURL }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(trimmed.isEmpty ? nil : trimmed, forKey: Self.baseURLKey)
        }
    }


    init() {
        if let data = try? Data(contentsOf: cacheURL(LowtideJSON.snapshotFile)),
           let cached = try? LowtideJSON.decoder().decode(MarketSnapshot.self, from: data) {
            apply(cached)
        }
    }

    func stock(_ code: String) -> StockSummary? { byCode[code] }

    /// 價格說明：「即時 13:25」或「收盤 12/04」。
    func priceCaption(_ code: String) -> String? {
        if let quote = liveQuotes[code] {
            let today = quote.date == Self.taipeiToday()
            let shortDate = String(quote.date.suffix(5)).replacingOccurrences(of: "-", with: "/")
            if today && MarketHours.isOpen { return "即時 \(quote.time)" }
            return today ? "今日 \(quote.time)" : "\(shortDate) \(quote.time)"
        }
        guard let date = snapshot?.date else { return nil }
        return "收盤 \(String(date.suffix(5)).replacingOccurrences(of: "-", with: "/"))"
    }

    /// 抓即時價並套用到這些股票；失敗時沿用收盤價，不顯示錯誤。
    func refreshLive(_ codes: [String]) async {
        let targets = Array(Set(codes)).compactMap { baseByCode[$0] }
        guard !targets.isEmpty, let quotes = try? await LiveQuoteClient.fetch(targets) else { return }
        let batchDate = snapshot?.date ?? ""
        for quote in quotes where quote.date >= batchDate {
            guard liveQuotes[quote.code] != quote, let base = baseByCode[quote.code] else { continue }
            liveQuotes[quote.code] = quote
            let updated = base.applying(quote)
            byCode[quote.code] = updated
            if let index = indexByCode[quote.code] { stocks[index] = updated }
        }
    }

    private static func taipeiToday() -> String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "Asia/Taipei")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    /// 下載最新的 stocks.json；失敗時保留快取的舊資料。
    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let data = try await download(LowtideJSON.snapshotFile)
            let fresh = try LowtideJSON.decoder().decode(MarketSnapshot.self, from: data)
            apply(fresh)
            try? save(data, as: LowtideJSON.snapshotFile)
            errorMessage = nil
            lastRefresh = Date()
        } catch {
            errorMessage = snapshot == nil
                ? "無法下載資料：\(error.localizedDescription)"
                : "無法更新，顯示上次下載的資料"
        }
    }

    /// 單檔明細：記憶體 → 網路 → 磁碟快取。
    func detail(for code: String) async throws -> StockDetail {
        if let cached = details[code] { return cached }
        let path = LowtideJSON.detailPath(for: code)
        do {
            let data = try await download(path)
            let detail = try LowtideJSON.decoder().decode(StockDetail.self, from: data)
            details[code] = detail
            try? save(data, as: path)
            return detail
        } catch {
            if let data = try? Data(contentsOf: cacheURL(path)),
               let detail = try? LowtideJSON.decoder().decode(StockDetail.self, from: data) {
                details[code] = detail
                return detail
            }
            throw error
        }
    }

    /// 代號開頭、名稱或產業包含關鍵字；代號完全相符的排最前面，其次依成交量。
    func search(_ query: String, limit: Int = 50) -> [StockSummary] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return stocks
            .compactMap { stock -> (StockSummary, Int)? in
                let code = stock.code.lowercased()
                if code == q { return (stock, 0) }
                if code.hasPrefix(q) { return (stock, 1) }
                if stock.name.lowercased().contains(q) { return (stock, 2) }
                if stock.industry?.lowercased().contains(q) == true { return (stock, 3) }
                return nil
            }
            .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.volume > $1.0.volume }
            .prefix(limit)
            .map(\.0)
    }

    private func apply(_ snapshot: MarketSnapshot) {
        self.snapshot = snapshot
        baseByCode = Dictionary(snapshot.stocks.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
        indexByCode = Dictionary(snapshot.stocks.enumerated().map { ($0.element.code, $0.offset) }, uniquingKeysWith: { first, _ in first })
        // 批次資料更新後，比它舊的即時價就不用了。
        liveQuotes = liveQuotes.filter { $0.value.date >= snapshot.date }
        stocks = snapshot.stocks.map { stock in liveQuotes[stock.code].map(stock.applying) ?? stock }
        byCode = Dictionary(stocks.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
        details = [:]
    }

    private func download(_ path: String) async throws -> Data {
        guard let url = URL(string: "\(baseURLString)/\(path)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadRevalidatingCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(http.statusCode == 404 ? .fileDoesNotExist : .badServerResponse)
        }
        return data
    }

    private func cacheURL(_ path: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lowtide", isDirectory: true)
            .appendingPathComponent(path)
    }

    private func save(_ data: Data, as path: String) throws {
        let url = cacheURL(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
