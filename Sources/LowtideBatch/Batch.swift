import Foundation
import LowtideCore

/// 每日批次：全部使用證交所、櫃買中心的「全市場」資料，不需要逐檔抓。
///
/// 1. 當日收盤價、本益比、本淨比、殖利率（4 次呼叫）。
/// 2. 補齊 5 年歷史：每週取一個交易日的全市場本益比、本淨比、殖利率與 ETF 收盤價，
///    存到 `data/history/`。第一次約 260 週，之後每週只多 1 週。
/// 3. 除權息：每年一次呼叫，今年與去年每次重抓。
/// 4. 月營收：證交所、櫃買中心的全市場月營收（最新一期每次重抓；過去月份從公開資訊觀測站補，一次就是全市場）。
/// 5. 季 EPS、季營收（個股頁圖表與一次性獲利、近期虧損的檢查）：從 FinMind 每次更新最多 `MAX_REFRESH` 檔，每檔 1 次呼叫。
/// 6. 用歷史組出每一檔的明細與合理價，寫出 `stocks.json`、`meta.json`、`stocks/<代號>.json`。
///
/// 環境變數：
/// - `DATA_DIR`：輸出資料夾，預設 `data`
/// - `HISTORY_BUDGET`：本次最多查詢幾個歷史日期，預設 400（足夠一次補齊 5 年）
/// - `MAX_REFRESH`：本次最多更新幾檔 EPS，預設 300
/// - `REFRESH_CODES`：優先更新 EPS 的代號，逗號分隔
/// - `FINMIND_TOKEN`：FinMind token，可不填
/// - `TWSE_DELAY`：證交所請求間隔秒數，預設 3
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
    var historyBudget: Int
    var delay: TimeInterval
    var priorityCodes: [String] = []

    static func fromEnvironment() -> Config {
        let env = ProcessInfo.processInfo.environment
        if let delay = env["TWSE_DELAY"].flatMap(Double.init) { OfficialHistory.twseDelay = delay }
        return Config(
            dataDirectory: URL(fileURLWithPath: env["DATA_DIR"] ?? "data", isDirectory: true),
            token: env["FINMIND_TOKEN"].flatMap { $0.isEmpty ? nil : $0 },
            maxRefresh: env["MAX_REFRESH"].flatMap(Int.init) ?? 300,
            historyBudget: env["HISTORY_BUDGET"].flatMap(Int.init) ?? 400,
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
    static let historyYears = 5
    /// 月營收保留幾個月的檔案（加上每個檔案裡的「去年當月」，共約 51 個月，夠畫 3 個完整年度）。
    static let revenueMonths = 38

    func run() async throws {
        let now = Date()
        let today = TaipeiDate.string(now)
        let referenceYear = TaipeiDate.year(now)
        let store = DataStore(root: config.dataDirectory)
        let history = HistoryStore(root: config.dataDirectory.appendingPathComponent("history", isDirectory: true))
        var notes: [String] = []

        // 1. 當日資料
        log("抓取證交所、櫃買中心當日資料…")
        var quotes = try await OfficialSources.fetchQuotes()
        quotes = Dictionary(quotes.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
            .values.sorted { $0.code < $1.code }
        guard quotes.count >= Self.minimumQuotes else { throw BatchError.tooFewQuotes(quotes.count) }
        let ratios = try await OfficialSources.fetchRatios()
        let tradeDate = quotes.map(\.date).max() ?? today
        log("共 \(quotes.count) 檔（交易日 \(tradeDate)），本益比資料 \(ratios.count) 檔")

        // 2–3. 歷史與除權息
        let updater = HistoryUpdater(store: history, log: log)
        do {
            let added = try await updater.updateWeeklySamples(today: now, years: Self.historyYears, budget: config.historyBudget)
            log("歷史取樣新增 \(added) 週")
        } catch {
            notes.append("歷史資料更新中斷：\(error)")
            log("⚠️ 歷史資料更新中斷：\(error)")
        }
        let cutoff = TaipeiDate.shift(DetailBuilder.shiftYear(today, by: -Self.historyYears), days: -7)
        history.prune(before: cutoff)
        do {
            let years = try await updater.updateDividends(currentYear: referenceYear, years: 10)
            log("除權息資料更新 \(years) 年")
        } catch {
            notes.append("除權息資料更新中斷：\(error)")
            log("⚠️ 除權息資料更新中斷：\(error)")
        }

        do {
            let revenue = try await updater.updateRevenue(months: Self.revenueMonths)
            log("月營收最新 \(revenue.latest ?? "—")，補抓 \(revenue.backfilled) 個月")
        } catch {
            notes.append("月營收更新中斷：\(error)")
            log("⚠️ 月營收更新中斷：\(error)")
        }
        let revenueHistory = history.revenueMonths().suffix(Self.revenueMonths + 1).map { (month: $0, points: history.revenue(month: $0)) }

        let dates = history.ratioDates().filter { $0 >= cutoff }
        var ratioHistory: [String: [(date: String, point: OfficialHistory.RatioPoint)]] = [:]
        var etfHistory: [String: [(date: String, close: Double)]] = [:]
        var ratiosByDate: [String: [String: OfficialHistory.RatioPoint]] = [:]
        for date in dates {
            let ratios = history.ratios(on: date)
            ratiosByDate[date] = ratios
            for (code, point) in ratios { ratioHistory[code, default: []].append((date, point)) }
            for (code, close) in history.etfCloses(on: date) { etfHistory[code, default: []].append((date, close)) }
        }

        // 大盤型 ETF 用的成分股加權本益比、本淨比（歷史 + 今天）。
        var benchmarkSeries: [IndexBuilder.Benchmark: [(date: String, point: IndexBuilder.Point)]] = [:]
        var benchmarkToday: [IndexBuilder.Benchmark: IndexBuilder.Point] = [:]
        do {
            let shares = try await OfficialSources.fetchShares()
            let todayCloses = Dictionary(quotes.map { ($0.code, $0.close) }, uniquingKeysWith: { first, _ in first })
            let todayRatios = ratios.mapValues { OfficialHistory.RatioPoint(per: $0.per, pbr: $0.pbr) }
            for benchmark in IndexBuilder.Benchmark.allCases {
                benchmarkSeries[benchmark] = dates.compactMap { date in
                    guard let points = ratiosByDate[date] else { return nil }
                    let closes = points.compactMapValues(\.impliedClose)
                    let point = IndexBuilder.compute(benchmark, ratios: points, closes: closes, shares: shares)
                    return point.per == nil && point.pbr == nil ? nil : (date, point)
                }
                benchmarkToday[benchmark] = IndexBuilder.compute(benchmark, ratios: todayRatios, closes: todayCloses, shares: shares)
                let today = benchmarkToday[benchmark]
                log("\(benchmark.rawValue)：今日本益比 \(today?.per.map { String(roundTo($0)) } ?? "—")、本淨比 \(today?.pbr.map { String(roundTo($0)) } ?? "—")，歷史 \(benchmarkSeries[benchmark]?.count ?? 0) 週")
            }
        } catch {
            notes.append("成分股資料更新失敗，大盤型 ETF 只用股利法：\(error)")
            log("⚠️ 成分股資料更新失敗：\(error)")
        }
        var dividendHistory: [String: [OfficialHistory.DividendRecord]] = [:]
        for year in history.dividendYears() {
            for record in history.dividends(year: year) ?? [] { dividendHistory[record.code, default: []].append(record) }
        }
        log("歷史：\(dates.count) 週（\(dates.first ?? "—") ～ \(dates.last ?? "—")），除權息 \(history.dividendYears().count) 年")
        if dates.count < 40 { notes.append("歷史只有 \(dates.count) 週，部分估值方法暫時無法計算") }

        // 產業別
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
        }

        // 5. 季 EPS
        let existing = store.loadDetails()
        var eps: [String: (quarters: [QuarterEPS], updatedAt: String?)] = existing.mapValues {
            ($0.quarterlyEPS, $0.epsUpdatedAt)
        }
        let epsQueue = epsRefreshQueue(quotes: quotes, existing: existing, today: today)
        var refreshed = 0
        for quote in epsQueue {
            do {
                let rows = try await finMind.statements(quote.code, since: TaipeiDate.string(daysBefore: 5 * 365 + 1, from: now))
                eps[quote.code] = (DetailBuilder.quarterlyEPS(rows), today)
                refreshed += 1
                if refreshed % 50 == 0 { log("  EPS 已更新 \(refreshed) / \(epsQueue.count)") }
            } catch FinMindError.quota(let message) {
                notes.append("FinMind 額度用完，本次 EPS 只更新 \(refreshed) 檔（\(message)）")
                log("⚠️ FinMind 額度用完，停止更新 EPS")
                break
            } catch {
                log("⚠️ \(quote.code) EPS 更新失敗：\(error)")
            }
        }
        log("EPS 更新 \(refreshed) 檔")

        // 6. 明細與摘要
        var written = 0
        var summaries: [StockSummary] = []
        for quote in quotes {
            let benchmark = quote.kind == .etf ? IndexBuilder.Benchmark.match(code: quote.code, name: quote.name) : nil
            let benchmarkHistory = benchmark.flatMap { b in benchmarkSeries[b].map { (name: b.rawValue, series: $0) } }
            let detail = DetailBuilder.build(
                code: quote.code, name: quote.name, kind: quote.kind, today: today,
                ratioSeries: ratioHistory[quote.code] ?? [],
                etfSeries: quote.kind == .etf ? (etfHistory[quote.code] ?? []) : [],
                dividends: dividendHistory[quote.code] ?? [],
                quarterlyEPS: eps[quote.code]?.quarters ?? [],
                epsUpdatedAt: eps[quote.code]?.updatedAt,
                monthlyRevenue: quote.kind == .stock ? DetailBuilder.monthlyRevenue(code: quote.code, history: revenueHistory) : nil,
                benchmark: benchmarkHistory
            )
            if hasChanged(detail, from: existing[quote.code]) {
                try store.save(detail)
                written += 1
            }
            // 大盤型 ETF 的「今日本益比、本淨比」用成分股加權值。
            var ratio = ratios[quote.code]
            if let benchmark, benchmarkHistory != nil, let today = benchmarkToday[benchmark] {
                ratio = DailyRatio(per: today.per.map { roundTo($0) }, pbr: today.pbr.map { roundTo($0) }, dividendYield: ratio?.dividendYield)
            }
            summaries.append(summary(
                for: quote, ratio: ratio, detail: detail,
                industry: industries[quote.code], referenceYear: referenceYear
            ))
        }

        let generatedAt = ISO8601DateFormatter().string(from: now)
        let valued = summaries.filter { $0.valuation != nil }.count
        try store.save(MarketSnapshot(date: tradeDate, generatedAt: generatedAt, stocks: summaries))
        try store.save(BatchMeta(
            date: tradeDate, generatedAt: generatedAt, stockCount: summaries.count, valuedCount: valued,
            detailCount: summaries.count, refreshedThisRun: refreshed, notes: notes
        ))
        log("完成：\(summaries.count) 檔，其中 \(valued) 檔有合理價；明細寫入 \(written) 檔；EPS 更新 \(refreshed) 檔")
    }

    /// 只有內容變了才重寫明細檔，避免每天產生大量無意義的 commit。
    func hasChanged(_ detail: StockDetail, from old: StockDetail?) -> Bool {
        guard let old else { return true }
        var comparable = detail
        comparable.updatedAt = old.updatedAt
        return comparable != old
    }

    /// EPS 更新順序：指定代號 → 從沒抓過的（成交量大的優先）→ 只抓過 3 年的（改成 5 年後補齊）→ 最久沒更新的。ETF 沒有 EPS。
    func epsRefreshQueue(quotes: [DailyQuote], existing: [String: StockDetail], today: String) -> [DailyQuote] {
        let stocks = quotes.filter { $0.kind == .stock }
        let priority = config.priorityCodes.compactMap { code in stocks.first { $0.code == code } }
        let never = stocks
            .filter { existing[$0.code]?.epsUpdatedAt == nil }
            .sorted { $0.volume > $1.volume }
        let stale = stocks
            .compactMap { quote in existing[quote.code]?.epsUpdatedAt.map { (quote, $0) } }
            .filter { $0.1 < TaipeiDate.shift(today, days: -30) }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
        // 以前只抓 3 年（12 季）；一週內抓過的先不重抓，避免上市未滿 5 年的公司每天重複。
        let short = stocks
            .filter { quote in
                guard let detail = existing[quote.code], let updated = detail.epsUpdatedAt else { return false }
                return detail.quarterlyEPS.count <= 12 && updated < TaipeiDate.shift(today, days: -7)
            }
            .sorted { $0.volume > $1.volume }
        var seen = Set<String>()
        let rest = (never + short + stale).filter { seen.insert($0.code).inserted }.filter { !config.priorityCodes.contains($0.code) }
        return Array((priority + rest).prefix(max(0, config.maxRefresh)))
    }

    func summary(
        for quote: DailyQuote, ratio: DailyRatio?, detail: StockDetail, industry: String?, referenceYear: Int
    ) -> StockSummary {
        let per = ratio?.per.flatMap { $0 > 0 ? $0 : nil }
        let pbr = ratio?.pbr.flatMap { $0 > 0 ? $0 : nil }
        var dividendYield = ratio?.dividendYield.flatMap { $0 > 0 ? $0 : nil }
        if dividendYield == nil, let cash = detail.cashDividendTTM {
            dividendYield = roundTo(cash / quote.close * 100)
        }
        // 官方的每股現金股利：櫃買中心直接提供；證交所用殖利率 × 收盤價換算。
        let dps = ratio?.dividendPerShare ?? ratio?.dividendYield.map { $0 * quote.close / 100 }
        let valuation = ValuationEngine.evaluate(
            kind: quote.kind, close: quote.close, perToday: per, pbrToday: pbr,
            dividendPerShareToday: dps, detail: detail, referenceYear: referenceYear, industry: industry
        )?.rounded()
        let eps = per.map { quote.close / $0 } ?? ValuationEngine.ttmEPS(detail.quarterlyEPS)

        return StockSummary(
            code: quote.code,
            name: quote.name,
            market: quote.market,
            kind: quote.kind,
            industry: quote.kind == .etf ? "ETF" : industry,
            close: quote.close,
            change: roundTo(quote.change),
            volume: quote.volume,
            per: per,
            pbr: pbr,
            dividendYield: dividendYield,
            epsTTM: quote.kind == .stock ? eps.map { roundTo($0) } : nil,
            consecutiveDividendYears: ValuationEngine.consecutiveDividendYears(detail.dividends, referenceYear: referenceYear),
            valuation: valuation,
            detailUpdatedAt: detail.updatedAt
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
