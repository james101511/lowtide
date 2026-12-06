import Foundation
import LowtideCore

/// `data/history/`：從官方全市場資料累積的歷史，避免每天重抓。
///
/// - `ratios/<日期>.json`：該日全市場 `{代號: [本益比, 本淨比, 殖利率, 每股股利]}`（每週一個交易日）
/// - `etf/<日期>.json`：該日 ETF 收盤價 `{代號: 收盤價}`
/// - `dividends/<年>.json`：該年全市場除權息紀錄
/// - `revenue/<年-月>.json`：該月全市場月營收 `{代號: [當月營收, 去年當月營收]}`（千元）
/// - `non-trading.json`：已確認不是交易日的日期
struct HistoryStore {
    var root: URL

    private var ratiosDirectory: URL { root.appendingPathComponent("ratios", isDirectory: true) }
    private var etfDirectory: URL { root.appendingPathComponent("etf", isDirectory: true) }
    private var dividendsDirectory: URL { root.appendingPathComponent("dividends", isDirectory: true) }
    private var revenueDirectory: URL { root.appendingPathComponent("revenue", isDirectory: true) }
    private var nonTradingFile: URL { root.appendingPathComponent("non-trading.json") }

    // MARK: 讀

    func ratioDates() -> [String] {
        files(in: ratiosDirectory).sorted()
    }

    func ratios(on date: String) -> [String: OfficialHistory.RatioPoint] {
        guard let raw: [String: [Double?]] = read(ratiosDirectory.appendingPathComponent("\(date).json")) else { return [:] }
        return raw.mapValues { values in
            func at(_ i: Int) -> Double? { i < values.count ? values[i] : nil }
            return OfficialHistory.RatioPoint(per: at(0), pbr: at(1), yield: at(2), dps: at(3), close: at(4))
        }
    }

    func etfCloses(on date: String) -> [String: Double] {
        read(etfDirectory.appendingPathComponent("\(date).json")) ?? [:]
    }

    func dividendYears() -> [Int] {
        files(in: dividendsDirectory).compactMap(Int.init).sorted()
    }

    func dividends(year: Int) -> [OfficialHistory.DividendRecord]? {
        read(dividendsDirectory.appendingPathComponent("\(year).json"))
    }

    func revenueMonths() -> [String] {
        files(in: revenueDirectory).sorted()
    }

    func revenue(month: String) -> [String: OfficialRevenue.Point] {
        guard let raw: [String: [Double?]] = read(revenueDirectory.appendingPathComponent("\(month).json")) else { return [:] }
        return raw.compactMapValues { values in
            guard let revenue = values.first ?? nil else { return nil }
            return OfficialRevenue.Point(revenue: revenue, lastYear: values.count > 1 ? values[1] : nil)
        }
    }

    func nonTradingDates() -> Set<String> {
        Set(read(nonTradingFile) ?? [String]())
    }

    // MARK: 寫

    func save(ratios: [String: OfficialHistory.RatioPoint], on date: String) throws {
        let raw = ratios.mapValues { point -> [Double?] in
            point.close == nil
                ? [point.per, point.pbr, point.yield, point.dps.map { roundTo($0, 4) }]
                : [point.per, point.pbr, point.yield, point.dps.map { roundTo($0, 4) }, point.close]
        }
        try write(raw, to: ratiosDirectory.appendingPathComponent("\(date).json"))
    }

    func save(etfCloses: [String: Double], on date: String) throws {
        try write(etfCloses, to: etfDirectory.appendingPathComponent("\(date).json"))
    }

    func save(dividends: [OfficialHistory.DividendRecord], year: Int) throws {
        try write(dividends.sorted { ($0.date, $0.code) < ($1.date, $1.code) }, to: dividendsDirectory.appendingPathComponent("\(year).json"))
    }

    func save(revenue: [String: OfficialRevenue.Point], month: String) throws {
        try write(revenue.mapValues { [$0.revenue, $0.lastYear] }, to: revenueDirectory.appendingPathComponent("\(month).json"))
    }

    func save(nonTrading: Set<String>) throws {
        try write(nonTrading.sorted(), to: nonTradingFile)
    }

    /// 刪除早於 `cutoff` 的取樣，讓 repo 只保留 5 年多一點的歷史。
    func prune(before cutoff: String) {
        for directory in [ratiosDirectory, etfDirectory, revenueDirectory] {
            for name in files(in: directory) where name < cutoff {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(name).json"))
            }
        }
    }

    // MARK: 共用

    private func files(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .map { String($0.dropLast(5)) }
    }

    private func read<T: Decodable>(_ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}

/// 從官方全市場資料補齊歷史。
struct HistoryUpdater {
    var store: HistoryStore
    var log: (String) -> Void

    /// 每週取一個交易日（優先週五），往回 `years` 年。最多呼叫 `budget` 個日期。
    /// 回傳本次新增的取樣數。
    func updateWeeklySamples(today: Date, years: Int, budget: Int) async throws -> Int {
        var nonTrading = store.nonTradingDates()
        let existing = Set(store.ratioDates())
        let todayString = TaipeiDate.string(today)
        let recent = TaipeiDate.string(daysBefore: 3, from: today)
        var added = 0
        var attempts = 0

        defer { try? store.save(nonTrading: nonTrading) }

        for friday in Self.fridays(endingAt: today, years: years) {
            let week = (0..<5).map { TaipeiDate.shift(friday, days: -$0) }
            if week.contains(where: existing.contains) { continue }

            for day in week where day <= todayString && !nonTrading.contains(day) {
                guard attempts < budget else { return added }
                attempts += 1

                async let twseRatios = OfficialHistory.twseRatios(on: day)
                async let tpexRatios = OfficialHistory.tpexRatios(on: day)
                guard let twse = try await twseRatios else {
                    _ = try? await tpexRatios
                    // 最近幾天可能只是資料還沒出來，不要記成非交易日。
                    if day < recent { nonTrading.insert(day) }
                    continue
                }
                let tpex = try await tpexRatios ?? [:]

                async let twseETF = OfficialHistory.twseETFCloses(on: day)
                async let tpexETF = OfficialHistory.tpexETFCloses(on: day)
                let etf = (try await twseETF ?? [:]).merging(try await tpexETF ?? [:]) { first, _ in first }

                try store.save(ratios: twse.merging(tpex) { first, _ in first }, on: day)
                try store.save(etfCloses: etf, on: day)
                added += 1
                if added % 20 == 0 { log("  歷史取樣已新增 \(added) 週") }
                break
            }
        }
        return added
    }

    /// 除權息：今年與去年每次都重抓，更早的年度沒有檔案才抓。
    func updateDividends(currentYear: Int, years: Int) async throws -> Int {
        let have = Set(store.dividendYears())
        var fetched = 0
        for year in (currentYear - years)...currentYear where year >= currentYear - 1 || !have.contains(year) {
            async let twse = OfficialHistory.twseDividends(year: year)
            async let tpex = OfficialHistory.tpexDividends(year: year)
            try store.save(dividends: try await twse + tpex, year: year)
            fetched += 1
        }
        return fetched
    }

    /// 月營收：最新一期每次重抓（公司陸續公布到 10 日）；往前 `months` 個月沒有檔案才從公開資訊觀測站補。
    /// 回傳最新月份與本次補抓的月數。
    func updateRevenue(months: Int) async throws -> (latest: String?, backfilled: Int) {
        let latest = try await OfficialRevenue.latest()
        for (month, points) in latest {
            let merged = store.revenue(month: month).merging(points) { _, new in new }
            try store.save(revenue: merged, month: month)
        }
        guard let newest = latest.keys.max() else { return (nil, 0) }

        let have = Set(store.revenueMonths())
        var backfilled = 0
        for offset in 1...max(1, months) {
            let month = ValuationEngine.shiftMonth(newest, by: -offset)
            guard !have.contains(month) else { continue }
            do {
                async let sii = OfficialRevenue.month(month, market: .sii)
                async let otc = OfficialRevenue.month(month, market: .otc)
                let merged = (try await sii ?? [:]).merging(try await otc ?? [:]) { first, _ in first }
                guard !merged.isEmpty else { continue }
                try store.save(revenue: merged, month: month)
                backfilled += 1
            } catch {
                // 公開資訊觀測站偶爾擋連線：這個月先跳過，下次批次再補。
                log("  \(month) 月營收補抓失敗：\(error)")
            }
        }
        return (newest, backfilled)
    }

    /// 從 `today` 所在週（或上一週）的週五往回。
    static func fridays(endingAt today: Date, years: Int) -> [String] {
        let weekday = TaipeiDate.calendar.component(.weekday, from: today) // 1 = 週日 … 6 = 週五
        let daysSinceFriday = (weekday - 6 + 7) % 7
        let lastFriday = TaipeiDate.string(daysBefore: daysSinceFriday, from: today)
        let weeks = years * 52 + 2
        return (0..<weeks).map { TaipeiDate.shift(lastFriday, days: -7 * $0) }
    }
}
