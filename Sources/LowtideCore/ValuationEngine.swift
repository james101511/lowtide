import Foundation

/// 合理價公式的參數。
///
/// 三種方法都是「基礎數字 × 這檔股票自己近 5 年的倍數分布（25 / 50 / 75 百分位）」：
/// - 本益比法：近 4 季 EPS × 本益比
/// - 股利法：近 12 個月現金股利 × (100 ÷ 殖利率)；殖利率越高價格越便宜，所以便宜價用 75 百分位殖利率
/// - 本淨比法：每股淨值 × 本淨比
public struct ValuationParameters: Codable, Hashable, Sendable {
    /// 股利法的配息穩定度檢查：近幾個完整年度。
    public var dividendYears: Int
    /// 本益比、本淨比、殖利率至少要有幾個取樣點（每週一點）的歷史才計算。
    public var minRatioSamples: Int
    /// 本益比或殖利率的 75 百分位 ÷ 25 百分位超過這個值，代表倍數忽高忽低（景氣循環、獲利或配息不穩），不用該方法。
    public var maxPERSpread: Double
    /// 股利法基礎數字的上限：近 3 個完整年度平均配息 × 這個倍數，避免一時暴增的配息讓價位虛高。
    public var dividendSpikeCap: Double
    /// 目前本益比（收盤價 ÷ 近 4 季 EPS）超過這個值，代表 EPS 太小，不用本益比法。
    public var maxCurrentPER: Double
    /// 各方法合理價最高 ÷ 最低超過這個值，標為「估值分歧」。
    public var maxMethodSpread: Double
    /// 目前 ROE 低於 5 年中位數的這個比例，視為獲利能力下滑（價值陷阱警示）。
    public var valueTrapROERatio: Double = 0.6

    public init(
        dividendYears: Int, minRatioSamples: Int, maxPERSpread: Double, dividendSpikeCap: Double,
        maxCurrentPER: Double, maxMethodSpread: Double
    ) {
        self.dividendYears = dividendYears
        self.minRatioSamples = minRatioSamples
        self.maxPERSpread = maxPERSpread
        self.dividendSpikeCap = dividendSpikeCap
        self.maxCurrentPER = maxCurrentPER
        self.maxMethodSpread = maxMethodSpread
    }

    public static let standard = ValuationParameters(
        dividendYears: 5,
        minRatioSamples: 40,
        maxPERSpread: 2.5,
        dividendSpikeCap: 1.3,
        maxCurrentPER: 100,
        maxMethodSpread: 2.5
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

    /// 股利法的配息穩定度檢查。
    ///
    /// - 股票：近 N 個完整年度中最多只能有 1 年沒配息（PRD：2 年以上沒配息不計算）。
    /// - ETF：至少有一個完整年度配過息；未滿 N 年時附註說明。
    public static func dividendEligibility(
        dividends: [DividendYear], kind: SecurityKind, referenceYear: Int, years: Int
    ) -> (eligible: Bool, note: String?) {
        let cashByYear = Dictionary(dividends.map { ($0.year, $0.cash) }, uniquingKeysWith: +)
        switch kind {
        case .stock:
            let paidYears = ((referenceYear - years)..<referenceYear).filter { (cashByYear[$0] ?? 0) > 0 }.count
            return (paidYears >= years - 1, nil)
        case .etf:
            guard let firstPaid = cashByYear.filter({ $0.value > 0 }).keys.min(), firstPaid < referenceYear else {
                return (false, nil)
            }
            let yearsUsed = referenceYear - firstPaid
            return (true, yearsUsed < years ? "配息紀錄未滿 \(years) 年，殖利率歷史較短" : nil)
        }
    }

    /// 股利法的基礎數字：近 12 個月現金股利，但不超過近 3 個完整年度平均的 `cap` 倍。
    public static func dividendBasis(
        ttm: Double, dividends: [DividendYear], referenceYear: Int, cap: Double
    ) -> (value: Double, note: String?) {
        let cashByYear = Dictionary(dividends.map { ($0.year, $0.cash) }, uniquingKeysWith: +)
        let recent = ((referenceYear - 3)..<referenceYear).compactMap { cashByYear[$0] }.filter { $0 > 0 }
        guard !recent.isEmpty else { return (ttm, nil) }
        let limit = recent.reduce(0, +) / Double(recent.count) * cap
        guard ttm > limit else { return (ttm, nil) }
        return (limit, "近 12 個月配息明顯高於過去，以近 \(recent.count) 年平均的 \(cap) 倍計算")
    }

    /// 預估殖利率法的推算過程。
    public struct ForwardDividend: Equatable, Sendable {
        /// 近 4 季 EPS
        public var trailingEPS: Double
        /// 近 3 個月營收 ÷ 去年同期
        public var revenueGrowth: Double
        /// 預估 EPS = 近 4 季 EPS × 營收成長
        public var forwardEPS: Double
        /// 配發率：今年配的現金股利 ÷ 去年 EPS（近幾年平均）
        public var payout: Double
        /// 預估股利 = 預估 EPS × 配發率
        public var dividend: Double
    }

    /// 用「營收 → EPS → 配發率」推估明年可配的現金股利。資料不足時回傳 nil。
    public static func forwardDividend(detail: StockDetail, referenceYear: Int) -> ForwardDividend? {
        let quarters = Array(detail.quarterlyEPS.suffix(4))
        guard quarters.count == 4 else { return nil }
        let trailingEPS = quarters.reduce(0) { $0 + $1.eps }
        guard trailingEPS > 0 else { return nil }

        // 營收成長：近 3 個月 ÷ 去年同 3 個月（同月份比較，避開淡旺季）。
        let months = detail.monthlyRevenue ?? []
        let byMonth = Dictionary(months.map { ($0.month, $0.revenue) }, uniquingKeysWith: { _, last in last })
        let recent = months.suffix(3)
        guard recent.count == 3 else { return nil }
        var current = 0.0, previous = 0.0
        for month in recent {
            guard let year = Int(month.month.prefix(4)),
                  let last = byMonth["\(year - 1)\(month.month.dropFirst(4))"], last > 0 else { return nil }
            current += month.revenue
            previous += last
        }
        guard previous > 0 else { return nil }
        let growth = Swift.min(Swift.max(current / previous, 0.5), 2.0)

        // 配發率：第 Y 年配的現金股利 ÷ 第 Y−1 年全年 EPS，取近幾年平均。
        let cashByYear = Dictionary(detail.dividends.map { ($0.year, $0.cash) }, uniquingKeysWith: +)
        let ratios = detail.annualEPS.compactMap { item -> Double? in
            guard item.eps > 0, let cash = cashByYear[item.year + 1], cash > 0, item.year + 1 < referenceYear + 1 else { return nil }
            return cash / item.eps
        }
        guard !ratios.isEmpty else { return nil }
        let payout = Swift.min(ratios.reduce(0, +) / Double(ratios.count), 1.0)

        let forwardEPS = trailingEPS * growth
        return ForwardDividend(
            trailingEPS: trailingEPS, revenueGrowth: growth, forwardEPS: forwardEPS,
            payout: payout, dividend: forwardEPS * payout
        )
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

    static func percentText(_ value: Double) -> String {
        "\((value * 100).rounded() / 100)%"
    }

    /// 計算一檔股票或 ETF 的合理價。三種方法都無法計算時回傳 nil。
    ///
    /// - Parameters:
    ///   - close: 收盤價。
    ///   - perToday: 今日本益比，用來反推近 4 季 EPS（= 收盤價 ÷ 本益比）；沒有時改用明細裡的季 EPS。
    ///   - pbrToday: 今日本淨比，用來反推每股淨值（每股淨值 = 收盤價 ÷ 本淨比）。
    ///   - dividendPerShareToday: 官方公布的最近股利年度每股現金股利；股票的股利法優先用它。
    ///   - referenceYear: 配息穩定度檢查的「今年」；檢查今年之前的完整年度。
    public static func evaluate(
        kind: SecurityKind,
        close: Double,
        perToday: Double? = nil,
        pbrToday: Double?,
        dividendPerShareToday: Double? = nil,
        detail: StockDetail,
        referenceYear: Int,
        industry: String? = nil,
        params: ValuationParameters = .standard
    ) -> Valuation? {
        guard close > 0 else { return nil }
        var results: [MethodResult] = []
        // 大盤型 ETF（有成分股基準）只用本益比法：本淨比會被權值股獲利能力的結構變化扭曲，
        // 市值型 ETF 的殖利率本來就低，都不適合判斷貴或便宜。
        let indexETF = kind == .etf && detail.benchmark != nil

        // 本益比法：EPS 太小或本益比忽高忽低時不用。
        // 股票用自己的本益比；大盤型 ETF 用成分股加權本益比（明細裡有 perStats 才會計算）。
        let eps = perToday.flatMap { $0 > 0 ? close / $0 : nil } ?? (kind == .stock ? ttmEPS(detail.quarterlyEPS) : nil)
        if let eps, eps > 0, close / eps <= params.maxCurrentPER,
           let stats = detail.perStats, stats.count >= params.minRatioSamples,
           stats.p25 > 0, stats.p75 / stats.p25 <= params.maxPERSpread {
            let multiples = ValuationBand(cheap: stats.p25, fair: stats.p50, expensive: stats.p75)
            results.append(MethodResult(method: .per, basis: eps, multiples: multiples, band: multiples.scaled(by: eps)))
        }

        // 股利法：和自己近 5 年的殖利率比較，不用固定倍數。
        let eligibility = dividendEligibility(
            dividends: detail.dividends, kind: kind, referenceYear: referenceYear, years: params.dividendYears
        )
        let recentCash = kind == .stock
            ? (dividendPerShareToday.flatMap { $0 > 0 ? $0 : nil } ?? detail.cashDividendTTM)
            : detail.cashDividendTTM
        if !indexETF, eligibility.eligible,
           let ttm = recentCash, ttm > 0,
           let yields = detail.yieldStats, yields.count >= params.minRatioSamples,
           yields.p25 > 0, yields.p75 / yields.p25 <= params.maxPERSpread {
            let basis = dividendBasis(ttm: ttm, dividends: detail.dividends, referenceYear: referenceYear, cap: params.dividendSpikeCap)
            let multiples = ValuationBand(cheap: 100 / yields.p75, fair: 100 / yields.p50, expensive: 100 / yields.p25)
            let note = ["近 5 年殖利率 \(percentText(yields.p75)) / \(percentText(yields.p50)) / \(percentText(yields.p25))", basis.note, eligibility.note]
                .compactMap { $0 }
                .joined(separator: "；")
            results.append(MethodResult(method: .dividend, basis: basis.value, multiples: multiples, band: multiples.scaled(by: basis.value), note: note))
        }

        // 預估殖利率法：營收 → 預估 EPS → × 配發率 → 預估股利 ÷ 自己的殖利率歷史。
        // 金融業的營收含投資損益、波動很大，不適合用營收推估 EPS。
        let isFinancial = industry?.contains("金融") == true
        if kind == .stock, !isFinancial,
           let forward = forwardDividend(detail: detail, referenceYear: referenceYear), forward.dividend > 0,
           let yields = detail.yieldStats, yields.count >= params.minRatioSamples,
           yields.p25 > 0, yields.p75 / yields.p25 <= params.maxPERSpread {
            let multiples = ValuationBand(cheap: 100 / yields.p75, fair: 100 / yields.p50, expensive: 100 / yields.p25)
            let growthText = "\(((forward.revenueGrowth - 1) * 1000).rounded() / 10)%"
            let note = "預估 EPS \((forward.forwardEPS * 100).rounded() / 100)（近 4 季 \((forward.trailingEPS * 100).rounded() / 100) × 近 3 個月營收年增 \(growthText)）"
                + "；配發率 \((forward.payout * 1000).rounded() / 10)%"
            results.append(MethodResult(
                method: .forwardYield, basis: forward.dividend, multiples: multiples,
                band: multiples.scaled(by: forward.dividend), note: note
            ))
        }

        // 本淨比法。
        if !indexETF, let pbr = pbrToday, pbr > 0,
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

        let fairs = results.map(\.band.fair)
        let spread = (fairs.max() ?? 0) / Swift.max(fairs.min() ?? 1, .leastNonzeroMagnitude)
        let label = spread > params.maxMethodSpread ? .divergent : label(close: close, band: band)

        return Valuation(
            methods: results,
            band: band,
            label: label,
            discount: (band.fair - close) / band.fair,
            spread: spread,
            warning: valueTrapWarning(kind: kind, label: label, perToday: perToday, pbrToday: pbrToday, detail: detail, params: params)
        )
    }

    /// 看起來便宜的股票，如果獲利能力明顯變差（ROE 低於 5 年中位數的六成）或正在虧損，給出警示。
    /// 長期走下坡的公司跟自己的歷史比永遠「便宜」，這就是價值陷阱。
    public static func valueTrapWarning(
        kind: SecurityKind, label: ValuationLabel, perToday: Double?, pbrToday: Double?,
        detail: StockDetail, params: ValuationParameters = .standard
    ) -> String? {
        guard kind == .stock, label == .cheap || label == .fairLow else { return nil }
        guard let per = perToday, per > 0 else {
            return "近 4 季虧損，只靠淨值或股利估值，留意價值陷阱"
        }
        guard let pbr = pbrToday, pbr > 0,
              let roe = detail.roeStats, roe.count >= params.minRatioSamples, roe.p50 > 0 else { return nil }
        let current = pbr / per * 100
        guard current < roe.p50 * params.valueTrapROERatio else { return nil }
        return "獲利能力下滑：ROE 約 \(percentText(current))，5 年中位數 \(percentText(roe.p50))，留意價值陷阱"
    }
}
