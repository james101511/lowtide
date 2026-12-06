import Foundation
import Observation
import LowtideCore

/// 下載並快取每日批次產生的 JSON。App 不直接呼叫任何外部 API。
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

    var baseURLString: String {
        get { UserDefaults.standard.string(forKey: Self.baseURLKey) ?? Self.defaultBaseURL }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(trimmed.isEmpty ? nil : trimmed, forKey: Self.baseURLKey)
        }
    }

    var stocks: [StockSummary] { snapshot?.stocks ?? [] }

    init() {
        if let data = try? Data(contentsOf: cacheURL(LowtideJSON.snapshotFile)),
           let cached = try? LowtideJSON.decoder().decode(MarketSnapshot.self, from: data) {
            apply(cached)
        }
    }

    func stock(_ code: String) -> StockSummary? { byCode[code] }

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
        byCode = Dictionary(snapshot.stocks.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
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
