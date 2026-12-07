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

    static func date(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    static func shift(_ text: String, days: Int) -> String {
        guard let date = date(text), let shifted = calendar.date(byAdding: .day, value: days, to: date) else { return text }
        return string(shifted)
    }

    private static func pad(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

func roundTo(_ value: Double, _ digits: Int = 2) -> Double {
    let factor = pow(10.0, Double(digits))
    return (value * factor).rounded() / factor
}

/// 用官方全市場歷史組出每一檔的明細。
enum DetailBuilder {
    struct Split {
        var date: String
        var factor: Double
    }

    struct DividendEvent {
        var exDate: String
        var cash: Double
        var stock: Double
    }

    static func build(
        code: String,
        name: String,
        kind: SecurityKind,
        today: String,
        ratioSeries: [(date: String, point: OfficialHistory.RatioPoint)],
        etfSeries: [(date: String, close: Double)],
        dividends: [OfficialHistory.DividendRecord],
        quarterlyEPS: [QuarterEPS],
        epsUpdatedAt: String?,
        monthlyRevenue: [MonthRevenue]? = nil,
        benchmark: (name: String, series: [(date: String, point: IndexBuilder.Point)])? = nil
    ) -> StockDetail {
        let splits = kind == .etf ? detectSplits(etfSeries) : []
        let events = dividendEvents(dividends, splits: splits)
        let (years, ttm, latestEx) = dividendYears(events, today: today)

        var perStats: RatioStats?
        var pbrStats: RatioStats?
        var yieldStats: RatioStats?
        var roeStats: RatioStats?
        var forwardYieldStats: RatioStats?
        var epsYearAgo: Double?
        var monthly: [MonthlyRatio] = []

        if kind == .stock {
            let from = ratioSeries.first?.date ?? today
            let to = ratioSeries.last?.date ?? today
            perStats = ValuationEngine.stats(ratioSeries.compactMap(\.point.per), from: from, to: to)
            pbrStats = ValuationEngine.stats(ratioSeries.compactMap(\.point.pbr), from: from, to: to)
            yieldStats = ValuationEngine.stats(ratioSeries.compactMap(\.point.yield), from: from, to: to)
            // ROE = 本淨比 ÷ 本益比（= 盈餘 ÷ 淨值），只取有獲利的取樣。
            roeStats = ValuationEngine.stats(
                ratioSeries.compactMap { item in
                    guard let per = item.point.per, per > 0, let pbr = item.point.pbr, pbr > 0 else { return nil }
                    return pbr / per * 100
                },
                from: from, to: to
            )
            let forward = forwardYields(ratioSeries)
            forwardYieldStats = ValuationEngine.stats(forward.map(\.yield), from: forward.first?.date ?? from, to: forward.last?.date ?? to)
            monthly = monthlyRatios(ratioSeries)
            epsYearAgo = Self.epsYearAgo(ratioSeries, quarterlyEPS: quarterlyEPS)
        } else {
            let series = trailingYields(prices: etfSeries, events: events, splits: splits)
            yieldStats = ValuationEngine.stats(series.map(\.yield), from: series.first?.date ?? today, to: series.last?.date ?? today)
            if let benchmark {
                let from = benchmark.series.first?.date ?? today
                let to = benchmark.series.last?.date ?? today
                perStats = ValuationEngine.stats(benchmark.series.compactMap(\.point.per), from: from, to: to)
                pbrStats = ValuationEngine.stats(benchmark.series.compactMap(\.point.pbr), from: from, to: to)
                monthly = monthlyRatios(benchmark.series.map { ($0.date, OfficialHistory.RatioPoint(per: $0.point.per, pbr: $0.point.pbr)) })
            }
        }

        let note = splits.isEmpty ? nil : "歷史股利已依股票分割調整（" + splits
            .map { "約 \($0.date) 1 拆 \(Int($0.factor))" }
            .joined(separator: "、") + "）"

        return StockDetail(
            code: code,
            name: name,
            kind: kind,
            updatedAt: today,
            quarterlyEPS: quarterlyEPS,
            dividends: years,
            cashDividendTTM: ttm,
            latestExDividendDate: latestEx,
            perStats: perStats.map(rounded),
            pbrStats: pbrStats.map(rounded),
            yieldStats: yieldStats.map(rounded),
            roeStats: roeStats.map(rounded),
            forwardYieldStats: forwardYieldStats.map(rounded),
            epsYearAgo: epsYearAgo.map { roundTo($0, 4) },
            benchmark: benchmark?.name,
            monthly: monthly,
            adjustmentNote: note,
            epsUpdatedAt: epsUpdatedAt,
            monthlyRevenue: monthlyRevenue
        )
    }

    /// 相鄰兩個取樣的收盤價相差接近整數倍（2、3、4…）視為股票分割。每週取樣，所以容許 15% 誤差。
    static func detectSplits(_ prices: [(date: String, close: Double)]) -> [Split] {
        var splits: [Split] = []
        for (previous, current) in zip(prices, prices.dropFirst()) where current.close > 0 {
            let ratio = previous.close / current.close
            let factor = ratio.rounded()
            if factor >= 2, abs(ratio - factor) / factor < 0.15 {
                splits.append(Split(date: current.date, factor: factor))
            }
        }
        return splits
    }

    /// 某日期之前發生的分割，累積要除以的倍數。
    static func splitFactor(before date: String, splits: [Split]) -> Double {
        splits.filter { $0.date > date }.reduce(1) { $0 * $1.factor }
    }

    static func dividendEvents(_ records: [OfficialHistory.DividendRecord], splits: [Split]) -> [DividendEvent] {
        records
            .map { record in
                let factor = splitFactor(before: record.date, splits: splits)
                return DividendEvent(exDate: record.date, cash: record.cash / factor, stock: record.stock / factor)
            }
            .sorted { $0.exDate < $1.exDate }
    }

    /// 每個取樣日的「近 12 個月現金股利 ÷ 收盤價」（%）。
    /// 從第一次配息滿一年後才開始算，避免第一年只配了一部分而低估殖利率。
    static func trailingYields(
        prices: [(date: String, close: Double)], events: [DividendEvent], splits: [Split]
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

    /// 財報日期 → 季別：03-31 → Q1 … 12-31 → Q4。保留最近 20 季（5 年）。
    static func quarterlyEPS(_ rows: [FinMindClient.StatementRow]) -> [QuarterEPS] {
        var byPeriod: [String: Double] = [:]
        var revenueByPeriod: [String: Double] = [:]
        for row in rows where row.type == "EPS" || row.type == "Revenue" {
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
            if row.type == "EPS" {
                byPeriod["\(year)\(quarter)"] = value
            } else {
                revenueByPeriod["\(year)\(quarter)"] = value
            }
        }
        return byPeriod
            .map { QuarterEPS(period: $0.key, eps: roundTo($0.value), revenue: revenueByPeriod[$0.key]) }
            .sorted { $0.period < $1.period }
            .suffix(20)
            .map { $0 }
    }

    /// 官方月營收（千元）→ 這一檔的月營收（元），由舊到新，保留近 51 個月。
    /// 每個月份檔同時有「當月」與「去年當月」，所以 15 個月的檔案就有 27 個月的營收；兩者都有時以當月公布的為準。
    static func monthlyRevenue(code: String, history: [(month: String, points: [String: OfficialRevenue.Point])]) -> [MonthRevenue]? {
        var byMonth: [String: Double] = [:]
        for (month, points) in history {
            guard let point = points[code], let lastYear = point.lastYear, lastYear > 0 else { continue }
            let previous = ValuationEngine.shiftMonth(month, by: -12)
            if byMonth[previous] == nil { byMonth[previous] = lastYear * 1000 }
        }
        for (month, points) in history {
            guard let point = points[code], point.revenue > 0 else { continue }
            byMonth[month] = point.revenue * 1000
        }
        guard !byMonth.isEmpty else { return nil }
        return byMonth.map { MonthRevenue(month: $0.key, revenue: $0.value) }.sorted { $0.month < $1.month }.suffix(51).map { $0 }
    }

    /// 約一年前（最新取樣往前 52 週）的近 4 季 EPS：當時的收盤價 ÷ 本益比；當時沒有本益比（虧損）為 0。
    /// 當時算不出收盤價（沒配息）時，改用季 EPS 明細的前 4 季合計。
    static func epsYearAgo(_ series: [(date: String, point: OfficialHistory.RatioPoint)], quarterlyEPS: [QuarterEPS]) -> Double? {
        if let latest = series.last?.date {
            let target = TaipeiDate.shift(latest, days: -364)
            let near = series.filter { abs(dayDistance($0.date, target)) <= 10 }
            if let sample = near.min(by: { abs(dayDistance($0.date, target)) < abs(dayDistance($1.date, target)) }) {
                if sample.point.per == nil, sample.point.pbr != nil { return 0 }
                if let per = sample.point.per, per > 0, let close = sample.point.impliedClose { return close / per }
            }
        }
        guard quarterlyEPS.count >= 8 else { return nil }
        return quarterlyEPS.suffix(8).prefix(4).reduce(0) { $0 + $1.eps }
    }

    private static func dayDistance(_ a: String, _ b: String) -> Int {
        guard let x = TaipeiDate.date(a), let y = TaipeiDate.date(b) else { return Int.max / 2 }
        return Int((x.timeIntervalSince(y) / 86400).rounded())
    }

    /// 每個取樣日的「隔年殖利率」（%）：約一年後官方公布的每股股利 ÷ 當天收盤價。
    /// 預估殖利率法的分子是預估的下一年度股利，倍數也要用同樣定義的殖利率。最近一年的取樣還不知道答案，不納入。
    static func forwardYields(_ series: [(date: String, point: OfficialHistory.RatioPoint)]) -> [(date: String, yield: Double)] {
        var result: [(date: String, yield: Double)] = []
        var later = 0
        for item in series {
            let target = TaipeiDate.shift(item.date, days: 364)
            while later < series.count, series[later].date < target { later += 1 }
            guard later < series.count, series[later].date <= TaipeiDate.shift(item.date, days: 378),
                  let close = item.point.impliedClose, close > 0,
                  let dps = series[later].point.dps, dps > 0 else { continue }
            result.append((item.date, dps / close * 100))
        }
        return result
    }

    /// 每月最後一個取樣的本益比與本淨比。
    static func monthlyRatios(_ series: [(date: String, point: OfficialHistory.RatioPoint)]) -> [MonthlyRatio] {
        var lastByMonth: [String: OfficialHistory.RatioPoint] = [:]
        for item in series {
            lastByMonth[String(item.date.prefix(7))] = item.point
        }
        return lastByMonth
            .map { MonthlyRatio(month: $0.key, per: $0.value.per.map { roundTo($0) }, pbr: $0.value.pbr.map { roundTo($0) }) }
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
            spread: spread.map { roundTo($0) },
            warnings: warnings,
            confidence: confidence,
            confidenceNote: confidenceNote,
            labelNote: labelNote
        )
    }
}
