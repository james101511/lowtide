import Foundation

/// 合理價公式的參數。預設值對應 PRD：百分位 25 / 50 / 75，股利倍數 16 / 20 / 32。
public struct ValuationParameters: Codable, Hashable, Sendable {
    /// 股利法倍數：16 倍 = 殖利率 6.25%，20 倍 = 5%，32 倍 = 3.125%。
    public var dividendMultiples: ValuationBand
    /// 股利法取幾年平均。
    public var dividendYears: Int
    /// 本益比、本淨比至少要有幾個交易日的歷史才計算。
    public var minRatioSamples: Int

    public init(dividendMultiples: ValuationBand, dividendYears: Int, minRatioSamples: Int) {
        self.dividendMultiples = dividendMultiples
        self.dividendYears = dividendYears
        self.minRatioSamples = minRatioSamples
    }

    public static let standard = ValuationParameters(
        dividendMultiples: ValuationBand(cheap: 16, fair: 20, expensive: 32),
        dividendYears: 5,
        minRatioSamples: 120
    )
}

public enum ValuationEngine {
    /// 線性內插百分位，p 介於 0...1。
    public static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        if sorted.count == 1 { return sorted[0] }
        let position = p * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = Swift.min(lower + 1, sorted.count - 1)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
    }

    /// 只取正值計算分布（虧損時本益比為 0 或負數，不納入）。
    public static func stats(_ values: [Double], from: String, to: String) -> RatioStats? {
        let positive = values.filter { $0 > 0 && $0.isFinite }
        guard
            let p25 = percentile(positive, 0.25),
            let p50 = percentile(positive, 0.5),
            let p75 = percentile(positive, 0.75),
            let low = positive.min(),
            let high = positive.max()
        else { return nil }
        return RatioStats(p25: p25, p50: p50, p75: p75, min: low, max: high, count: positive.count, from: from, to: to)
    }

    /// 近 4 季 EPS 合計。
    public static func ttmEPS(_ quarters: [QuarterEPS]) -> Double? {
        guard quarters.count >= 4 else { return nil }
        return quarters.suffix(4).reduce(0) { $0 + $1.eps }
    }

    /// 股利法的基礎數字：近 N 個完整年度的平均現金股利。
    ///
    /// - 股票：N 年中最多只能有 1 年沒配息，否則不計算（PRD：2 年以上沒配息不計算）。
    /// - ETF：成立未滿 N 年時，用實際配息年數平均，並附註說明。
    public static func dividendBasis(
        dividends: [DividendYear], kind: SecurityKind, referenceYear: Int, years: Int
    ) -> (average: Double, yearsUsed: Int, note: String?)? {
        let windowStart = referenceYear - years
        let cashByYear = Dictionary(dividends.map { ($0.year, $0.cash) }, uniquingKeysWith: +)

        switch kind {
        case .stock:
            let window = windowStart..<referenceYear
            let paidYears = window.filter { (cashByYear[$0] ?? 0) > 0 }.count
            guard paidYears >= years - 1 else { return nil }
            let total = window.reduce(0) { $0 + (cashByYear[$1] ?? 0) }
            guard total > 0 else { return nil }
            return (total / Double(years), years, nil)

        case .etf:
            guard let firstPaid = cashByYear.filter({ $0.value > 0 }).keys.min() else { return nil }
            let start = Swift.max(windowStart, firstPaid)
            let yearsUsed = referenceYear - start
            guard yearsUsed >= 1 else { return nil }
            let total = (start..<referenceYear).reduce(0) { $0 + (cashByYear[$1] ?? 0) }
            guard total > 0 else { return nil }
            let note = yearsUsed < years ? "資料未滿 \(years) 年（以 \(yearsUsed) 年平均）" : nil
            return (total / Double(yearsUsed), yearsUsed, note)
        }
    }

    /// 從去年往回數，連續有配現金股利的年數。
    public static func consecutiveDividendYears(_ dividends: [DividendYear], referenceYear: Int) -> Int {
        let cashByYear = Dictionary(dividends.map { ($0.year, $0.cash) }, uniquingKeysWith: +)
        var count = 0
        var year = referenceYear - 1
        while (cashByYear[year] ?? 0) > 0 {
            count += 1
            year -= 1
        }
        return count
    }

    public static func label(close: Double, band: ValuationBand) -> ValuationLabel {
        if close <= band.cheap { return .cheap }
        if close <= band.fair { return .fairLow }
        if close <= band.expensive { return .fairHigh }
        return .expensive
    }

    static func median(_ values: [Double]) -> Double {
        percentile(values, 0.5) ?? 0
    }

    /// 計算一檔股票或 ETF 的合理價。三種方法都無法計算時回傳 nil。
    ///
    /// - Parameters:
    ///   - close: 收盤價。
    ///   - pbrToday: 今日本淨比，用來反推每股淨值（每股淨值 = 收盤價 ÷ 本淨比）。
    ///   - referenceYear: 計算股利平均時的「今年」；取今年之前的完整年度。
    public static func evaluate(
        kind: SecurityKind,
        close: Double,
        pbrToday: Double?,
        detail: StockDetail,
        referenceYear: Int,
        params: ValuationParameters = .standard
    ) -> Valuation? {
        guard close > 0 else { return nil }
        var results: [MethodResult] = []

        if kind == .stock,
           let eps = ttmEPS(detail.quarterlyEPS), eps > 0,
           let stats = detail.perStats, stats.count >= params.minRatioSamples {
            let multiples = ValuationBand(cheap: stats.p25, fair: stats.p50, expensive: stats.p75)
            results.append(MethodResult(method: .per, basis: eps, multiples: multiples, band: multiples.scaled(by: eps)))
        }

        if let basis = dividendBasis(
            dividends: detail.dividends, kind: kind, referenceYear: referenceYear, years: params.dividendYears
        ) {
            let multiples = params.dividendMultiples
            results.append(MethodResult(
                method: .dividend, basis: basis.average, multiples: multiples,
                band: multiples.scaled(by: basis.average), note: basis.note
            ))
        }

        if kind == .stock,
           let pbr = pbrToday, pbr > 0,
           let stats = detail.pbrStats, stats.count >= params.minRatioSamples {
            let bookValue = close / pbr
            let multiples = ValuationBand(cheap: stats.p25, fair: stats.p50, expensive: stats.p75)
            results.append(MethodResult(method: .pbr, basis: bookValue, multiples: multiples, band: multiples.scaled(by: bookValue)))
        }

        guard !results.isEmpty else { return nil }
        let band = ValuationBand(
            cheap: median(results.map(\.band.cheap)),
            fair: median(results.map(\.band.fair)),
            expensive: median(results.map(\.band.expensive))
        )
        guard band.fair > 0 else { return nil }
        return Valuation(
            methods: results,
            band: band,
            label: label(close: close, band: band),
            discount: (band.fair - close) / band.fair
        )
    }
}
