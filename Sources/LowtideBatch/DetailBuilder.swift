import Foundation
import LowtideCore

/// 台灣時間（UTC+8，無日光節約）的日期工具。固定時差，不依賴容器裡的時區資料。
enum TaipeiDate {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar
    }()

    static func string(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year!)-\(pad(parts.month!))-\(pad(parts.day!))"
    }

    static func year(_ date: Date) -> Int {
        calendar.component(.year, from: date)
    }

    static func string(daysBefore days: Int, from date: Date) -> String {
        string(calendar.date(byAdding: .day, value: -days, to: date)!)
    }

    private static func pad(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

func roundTo(_ value: Double, _ digits: Int = 2) -> Double {
    let factor = pow(10.0, Double(digits))
    return (value * factor).rounded() / factor
}

enum DetailBuilder {
    static func build(
        code: String,
        name: String,
        kind: SecurityKind,
        today: String,
        ratios: [FinMindClient.RatioRow],
        statements: [FinMindClient.StatementRow],
        dividends: [FinMindClient.DividendRow],
        prices: [FinMindClient.PriceRow] = []
    ) -> StockDetail {
        let sortedPrices = prices.filter { $0.close > 0 }.sorted { $0.date < $1.date }
        let splits = detectSplits(sortedPrices)
        let events = dividendEvents(dividends, splits: splits)
        let quarterly = quarterlyEPS(statements)
        let (years, ttm, latestEx) = dividendYears(events, today: today)
        let sortedRatios = ratios.sorted { $0.date < $1.date }
        let from = sortedRatios.first?.date ?? today
        let to = sortedRatios.last?.date ?? today

        // 殖利率歷史：股票用 FinMind 的每日殖利率；ETF 用股價與近 12 個月配息自行計算（已調整分割）。
        let yieldStats: RatioStats?
        if kind == .stock {
            yieldStats = ValuationEngine.stats(sortedRatios.compactMap(\.dividend_yield), from: from, to: to)
        } else {
            let series = trailingYields(prices: sortedPrices, events: events, splits: splits)
            yieldStats = ValuationEngine.stats(series.map(\.yield), from: series.first?.date ?? today, to: series.last?.date ?? today)
        }

        let note = splits.isEmpty ? nil : "歷史股利已依股票分割調整（" + splits
            .map { "\($0.date) 1 拆 \(Int($0.factor))" }
            .joined(separator: "、") + "）"

        return StockDetail(
            code: code,
            name: name,
            kind: kind,
            updatedAt: today,
            quarterlyEPS: quarterly,
            dividends: years,
            cashDividendTTM: ttm,
            latestExDividendDate: latestEx,
            perStats: ValuationEngine.stats(sortedRatios.compactMap(\.PER), from: from, to: to).map(rounded),
            pbrStats: ValuationEngine.stats(sortedRatios.compactMap(\.PBR), from: from, to: to).map(rounded),
            yieldStats: yieldStats.map(rounded),
            monthly: monthly(sortedRatios),
            adjustmentNote: note
        )
    }

    struct Split {
        var date: String
        var factor: Double
    }

    struct DividendEvent {
        var exDate: String
        var cash: Double
        var stock: Double
    }

    /// 相鄰兩個交易日收盤價相差接近整數倍（2、3、4…）視為股票分割。
    static func detectSplits(_ sortedPrices: [FinMindClient.PriceRow]) -> [Split] {
        var splits: [Split] = []
        for (previous, current) in zip(sortedPrices, sortedPrices.dropFirst()) {
            let ratio = previous.close / current.close
            let factor = ratio.rounded()
            if factor >= 2, abs(ratio - factor) / factor < 0.08 {
                splits.append(Split(date: current.date, factor: factor))
            }
        }
        return splits
    }

    /// 某日期之前發生的分割，累積要除以的倍數。
    static func splitFactor(before date: String, splits: [Split]) -> Double {
        splits.filter { $0.date > date }.reduce(1) { $0 * $1.factor }
    }

    /// 整理成除權息事件，分割前的金額換算成分割後的每股金額。
    static func dividendEvents(_ rows: [FinMindClient.DividendRow], splits: [Split]) -> [DividendEvent] {
        rows.compactMap { row in
            let cash = (row.CashEarningsDistribution ?? 0) + (row.CashStatutorySurplus ?? 0)
            let stock = (row.StockEarningsDistribution ?? 0) + (row.StockStatutorySurplus ?? 0)
            guard cash > 0 || stock > 0 else { return nil }
            let exDate = [row.CashExDividendTradingDate, row.StockExDividendTradingDate]
                .compactMap { $0 }
                .first { !$0.isEmpty } ?? row.date
            let factor = splitFactor(before: exDate, splits: splits)
            return DividendEvent(exDate: exDate, cash: cash / factor, stock: stock / factor)
        }
        .sorted { $0.exDate < $1.exDate }
    }

    /// 每個交易日的「近 12 個月現金股利 ÷ 收盤價」（%）。
    /// 從第一次配息滿一年後才開始算，避免第一年只配了一部分而低估殖利率。
    static func trailingYields(
        prices: [FinMindClient.PriceRow], events: [DividendEvent], splits: [Split]
    ) -> [(date: String, yield: Double)] {
        let cashEvents = events.filter { $0.cash > 0 }
        guard let first = cashEvents.first else { return [] }
        let start = shiftYear(first.exDate, by: 1)
        return prices.compactMap { price in
            guard price.date >= start else { return nil }
            let windowStart = shiftYear(price.date, by: -1)
            let cash = cashEvents
                .filter { $0.exDate > windowStart && $0.exDate <= price.date }
                .reduce(0) { $0 + $1.cash }
            let close = price.close / splitFactor(before: price.date, splits: splits)
            guard cash > 0, close > 0 else { return nil }
            return (price.date, cash / close * 100)
        }
    }

    /// 財報日期 → 季別：03-31 → Q1 … 12-31 → Q4。保留最近 12 季。
    static func quarterlyEPS(_ rows: [FinMindClient.StatementRow]) -> [QuarterEPS] {
        var byPeriod: [String: Double] = [:]
        for row in rows where row.type == "EPS" {
            guard let value = row.value, row.date.count >= 7 else { continue }
            let year = row.date.prefix(4)
            let quarter: String
            switch row.date.dropFirst(5).prefix(2) {
            case "03": quarter = "Q1"
            case "06": quarter = "Q2"
            case "09": quarter = "Q3"
            case "12": quarter = "Q4"
            default: continue
            }
            byPeriod["\(year)\(quarter)"] = value
        }
        return byPeriod
            .map { QuarterEPS(period: $0.key, eps: roundTo($0.value)) }
            .sorted { $0.period < $1.period }
            .suffix(12)
            .map { $0 }
    }

    /// 依除權息日所在年份加總股利；回傳年度表、近 12 個月現金股利、最近一次除權息日。
    static func dividendYears(
        _ events: [DividendEvent], today: String
    ) -> (years: [DividendYear], cashTTM: Double?, latestEx: String?) {
        let oneYearAgo = shiftYear(today, by: -1)
        var byYear: [Int: DividendYear] = [:]
        var cashTTM = 0.0
        var latestEx: String?

        for event in events {
            guard let year = Int(event.exDate.prefix(4)) else { continue }
            var entry = byYear[year] ?? DividendYear(year: year, cash: 0, stock: 0, payments: 0)
            entry.cash += event.cash
            entry.stock += event.stock
            if event.cash > 0 { entry.payments += 1 }
            byYear[year] = entry

            if event.exDate <= today {
                if event.exDate > oneYearAgo { cashTTM += event.cash }
                if latestEx == nil || event.exDate > latestEx! { latestEx = event.exDate }
            }
        }

        let years = byYear.values
            .map { DividendYear(year: $0.year, cash: roundTo($0.cash, 4), stock: roundTo($0.stock, 4), payments: $0.payments) }
            .sorted { $0.year < $1.year }
            .suffix(11)
            .map { $0 }
        return (years, cashTTM > 0 ? roundTo(cashTTM, 4) : nil, latestEx)
    }

    /// 每月最後一個交易日的本益比與本淨比。
    static func monthly(_ sortedRatios: [FinMindClient.RatioRow]) -> [MonthlyRatio] {
        var lastByMonth: [String: FinMindClient.RatioRow] = [:]
        for row in sortedRatios {
            lastByMonth[String(row.date.prefix(7))] = row
        }
        return lastByMonth
            .map { month, row in
                MonthlyRatio(
                    month: month,
                    per: row.PER.flatMap { $0 > 0 ? roundTo($0) : nil },
                    pbr: row.PBR.flatMap { $0 > 0 ? roundTo($0) : nil }
                )
            }
            .sorted { $0.month < $1.month }
    }

    static func shiftYear(_ date: String, by years: Int) -> String {
        guard let year = Int(date.prefix(4)) else { return date }
        return "\(year + years)\(date.dropFirst(4))"
    }

    static func rounded(_ stats: RatioStats) -> RatioStats {
        RatioStats(
            p25: roundTo(stats.p25), p50: roundTo(stats.p50), p75: roundTo(stats.p75),
            min: roundTo(stats.min), max: roundTo(stats.max), count: stats.count, from: stats.from, to: stats.to
        )
    }
}

extension Valuation {
    /// 寫入 JSON 前四捨五入，減少檔案大小與無意義的差異。
    func rounded() -> Valuation {
        func r(_ b: ValuationBand) -> ValuationBand {
            ValuationBand(cheap: roundTo(b.cheap), fair: roundTo(b.fair), expensive: roundTo(b.expensive))
        }
        return Valuation(
            methods: methods.map {
                MethodResult(method: $0.method, basis: roundTo($0.basis, 4), multiples: r($0.multiples), band: r($0.band), note: $0.note)
            },
            band: r(self.band),
            label: label,
            discount: roundTo(discount, 4),
            spread: spread.map { roundTo($0) }
        )
    }
}
