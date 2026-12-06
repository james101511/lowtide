import Foundation
import LowtideCore

/// 每日批次：
/// 1. 抓證交所、櫃買中心全市場收盤價與本益比（4 次呼叫）。
/// 2. 從 FinMind 回補或更新最多 `MAX_REFRESH` 檔的明細（EPS、股利、5 年本益比 / 本淨比 / 殖利率）。
///    尚未有明細的先做（成交量大的優先），其餘依最後更新日期由舊到新輪流更新。
/// 3. 用明細算出每檔的合理價，寫出 `stocks.json` 與 `meta.json`。
///
/// 環境變數：
/// - `DATA_DIR`：輸出資料夾，預設 `data`
/// - `FINMIND_TOKEN`：FinMind token，可不填（額度較低）
/// - `MAX_REFRESH`：本次最多更新幾檔明細，預設 150
/// - `FINMIND_DELAY`：每次呼叫 FinMind 間隔秒數，預設 0.5
/// - `REFRESH_CODES`：優先更新的代號，逗號分隔（例如 `2330,0050`）
@main
struct LowtideBatch {
    static func main() async {
        do {
            try await Runner(config: .fromEnvironment()).run()
        } catch {
            FileHandle.standardError.write(Data("批次失敗：\(error)\n".utf8))
            exit(1)
        }
    }
}

struct Config {
    var dataDirectory: URL
    var token: String?
    var maxRefresh: Int
    var delay: TimeInterval
    var priorityCodes: [String] = []

    static func fromEnvironment() -> Config {
        let env = ProcessInfo.processInfo.environment
        return Config(
            dataDirectory: URL(fileURLWithPath: env["DATA_DIR"] ?? "data", isDirectory: true),
            token: env["FINMIND_TOKEN"].flatMap { $0.isEmpty ? nil : $0 },
            maxRefresh: env["MAX_REFRESH"].flatMap(Int.init) ?? 150,
            delay: env["FINMIND_DELAY"].flatMap(Double.init) ?? 0.5,
            priorityCodes: (env["REFRESH_CODES"] ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        )
    }
}

enum BatchError: Error, CustomStringConvertible {
    case tooFewQuotes(Int)

    var description: String {
        switch self {
        case let .tooFewQuotes(count): return "收盤資料只有 \(count) 檔，可能是來源異常，本次不寫入任何檔案"
        }
    }
}

struct Runner {
    var config: Config

    /// 官方資料少於這個數量就視為異常，不覆蓋舊資料。
    static let minimumQuotes = 1500

    func run() async throws {
        let now = Date()
        let today = TaipeiDate.string(now)
        let referenceYear = TaipeiDate.year(now)
        let store = DataStore(root: config.dataDirectory)
        var notes: [String] = []

        log("抓取證交所、櫃買中心當日資料…")
        var quotes = try await OfficialSources.fetchQuotes()
        quotes = Dictionary(quotes.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
            .values.sorted { $0.code < $1.code }
        guard quotes.count >= Self.minimumQuotes else { throw BatchError.tooFewQuotes(quotes.count) }
        let ratios = try await OfficialSources.fetchRatios()
        let tradeDate = quotes.map(\.date).max() ?? today
        log("共 \(quotes.count) 檔（交易日 \(tradeDate)），本益比資料 \(ratios.count) 檔")

        let previous = store.loadSnapshot()
        var industries = Dictionary(
            (previous?.stocks ?? []).compactMap { stock in stock.industry.map { (stock.code, $0) } },
            uniquingKeysWith: { first, _ in first }
        )

        let finMind = FinMindClient(token: config.token, delay: config.delay)
        do {
            var seen = Set<String>()
            for row in try await finMind.info() {
                guard let category = row.industry_category, !category.isEmpty else { continue }
                // 同一檔可能同時列在「電子工業」與更細的產業，保留較細的那個。
                if seen.insert(row.stock_id).inserted || industries[row.stock_id] == "電子工業" {
                    industries[row.stock_id] = category
                }
            }
        } catch {
            notes.append("產業別沿用上次資料：\(error)")
            log("⚠️ 產業別更新失敗：\(error)")
        }

        var details = store.loadDetails()
        log("已有明細 \(details.count) 檔")

        let queue = refreshQueue(quotes: quotes, details: details, today: today)
        log("本次預計更新 \(queue.count) 檔明細（上限 \(config.maxRefresh)）")
        var refreshed = 0
        var consecutiveFailures = 0
        for (index, quote) in queue.enumerated() {
            do {
                let detail = try await fetchDetail(quote, client: finMind, now: now, today: today)
                try store.save(detail)
                details[quote.code] = detail
                refreshed += 1
                consecutiveFailures = 0
                if (index + 1) % 25 == 0 { log("  已更新 \(index + 1) / \(queue.count)") }
            } catch let error as FinMindError {
                if case .quota = error {
                    notes.append("FinMind 額度用完，本次只更新 \(refreshed) 檔明細")
                    log("⚠️ \(error)，停止更新明細")
                    break
                }
                consecutiveFailures += 1
                log("⚠️ \(quote.code) 明細更新失敗：\(error)")
            } catch {
                consecutiveFailures += 1
                log("⚠️ \(quote.code) 明細更新失敗：\(error)")
            }
            if consecutiveFailures >= 10 {
                notes.append("連續 10 檔明細更新失敗，提前停止")
                log("⚠️ 連續失敗 10 次，停止更新明細")
                break
            }
        }

        let summaries = quotes.map { quote in
            summary(for: quote, ratio: ratios[quote.code], detail: details[quote.code],
                    industry: industries[quote.code], referenceYear: referenceYear)
        }
        let generatedAt = ISO8601DateFormatter().string(from: now)
        let valued = summaries.filter { $0.valuation != nil }.count

        try store.save(MarketSnapshot(date: tradeDate, generatedAt: generatedAt, stocks: summaries))
        try store.save(BatchMeta(
            date: tradeDate, generatedAt: generatedAt, stockCount: summaries.count, valuedCount: valued,
            detailCount: details.count, refreshedThisRun: refreshed, notes: notes
        ))
        log("完成：\(summaries.count) 檔，其中 \(valued) 檔有合理價；本次更新明細 \(refreshed) 檔")
    }

    /// 沒有明細的先做（成交量大的優先），再依明細更新日期由舊到新；今天已更新的跳過。
    func refreshQueue(quotes: [DailyQuote], details: [String: StockDetail], today: String) -> [DailyQuote] {
        // 沒有明細、或明細是舊格式（缺殖利率歷史）的，都要優先回補。
        func current(_ code: String) -> StockDetail? {
            details[code].flatMap { $0.schemaVersion == StockDetail.currentSchemaVersion ? $0 : nil }
        }
        let missing = quotes.filter { current($0.code) == nil }.sorted { $0.volume > $1.volume }
        let stale = quotes
            .compactMap { quote in current(quote.code).map { (quote, $0.updatedAt) } }
            .filter { $0.1 < today }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
        let priority = config.priorityCodes.compactMap { code in quotes.first { $0.code == code } }
        let rest = (missing + stale).filter { !config.priorityCodes.contains($0.code) }
        return Array((priority + rest).prefix(max(0, config.maxRefresh)))
    }

    func fetchDetail(_ quote: DailyQuote, client: FinMindClient, now: Date, today: String) async throws -> StockDetail {
        let fiveYearsAgo = TaipeiDate.string(daysBefore: 5 * 365 + 1, from: now)
        let threeYearsAgo = TaipeiDate.string(daysBefore: 3 * 365 + 1, from: now)
        let elevenYearsAgo = "\(TaipeiDate.year(now) - 11)-01-01"

        var ratios: [FinMindClient.RatioRow] = []
        var statements: [FinMindClient.StatementRow] = []
        var prices: [FinMindClient.PriceRow] = []
        if quote.kind == .stock {
            ratios = try await client.ratios(quote.code, since: fiveYearsAgo)
            statements = try await client.statements(quote.code, since: threeYearsAgo)
        } else {
            // ETF 沒有本益比資料，用 5 年股價自行計算殖利率歷史，並偵測股票分割。
            prices = try await client.prices(quote.code, since: fiveYearsAgo)
        }
        let dividends = try await client.dividends(quote.code, since: elevenYearsAgo)

        return DetailBuilder.build(
            code: quote.code, name: quote.name, kind: quote.kind, today: today,
            ratios: ratios, statements: statements, dividends: dividends, prices: prices
        )
    }

    func summary(
        for quote: DailyQuote, ratio: DailyRatio?, detail: StockDetail?, industry: String?, referenceYear: Int
    ) -> StockSummary {
        var dividendYield = ratio?.dividendYield.flatMap { $0 > 0 ? $0 : nil }
        if dividendYield == nil, let cash = detail?.cashDividendTTM {
            dividendYield = roundTo(cash / quote.close * 100)
        }
        let valuation = detail.flatMap {
            ValuationEngine.evaluate(
                kind: quote.kind, close: quote.close, pbrToday: ratio?.pbr, detail: $0, referenceYear: referenceYear
            )?.rounded()
        }
        return StockSummary(
            code: quote.code,
            name: quote.name,
            market: quote.market,
            kind: quote.kind,
            industry: quote.kind == .etf ? "ETF" : industry,
            close: quote.close,
            change: roundTo(quote.change),
            volume: quote.volume,
            per: ratio?.per.flatMap { $0 > 0 ? $0 : nil },
            pbr: ratio?.pbr.flatMap { $0 > 0 ? $0 : nil },
            dividendYield: dividendYield,
            epsTTM: detail.flatMap { ValuationEngine.ttmEPS($0.quarterlyEPS) }.map { roundTo($0) },
            consecutiveDividendYears: detail.map { ValuationEngine.consecutiveDividendYears($0.dividends, referenceYear: referenceYear) },
            valuation: valuation,
            detailUpdatedAt: detail?.updatedAt
        )
    }

    func log(_ message: String) {
        print(message)
        fflush(stdout)
    }
}

/// 讀寫 data/ 資料夾裡的 JSON 檔。
struct DataStore {
    var root: URL

    private var detailDirectory: URL { root.appendingPathComponent(LowtideJSON.detailDirectory, isDirectory: true) }

    func loadSnapshot() -> MarketSnapshot? {
        let url = root.appendingPathComponent(LowtideJSON.snapshotFile)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? LowtideJSON.decoder().decode(MarketSnapshot.self, from: data)
    }

    func loadDetails() -> [String: StockDetail] {
        let files = (try? FileManager.default.contentsOfDirectory(at: detailDirectory, includingPropertiesForKeys: nil)) ?? []
        var details: [String: StockDetail] = [:]
        let decoder = LowtideJSON.decoder()
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let detail = try? decoder.decode(StockDetail.self, from: data) else { continue }
            details[detail.code] = detail
        }
        return details
    }

    func save(_ detail: StockDetail) throws {
        try write(detail, to: root.appendingPathComponent(LowtideJSON.detailPath(for: detail.code)))
    }

    func save(_ snapshot: MarketSnapshot) throws {
        try write(snapshot, to: root.appendingPathComponent(LowtideJSON.snapshotFile))
    }

    func save(_ meta: BatchMeta) throws {
        let encoder = LowtideJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try write(meta, to: root.appendingPathComponent(LowtideJSON.metaFile), encoder: encoder)
    }

    private func write<T: Encodable>(_ value: T, to url: URL, encoder: JSONEncoder = LowtideJSON.encoder()) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}
