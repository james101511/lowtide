import Foundation

/// 合理價公式的參數。
///
/// 每種方法都是「基礎數字 × 這檔股票自己近 5 年的倍數分布（25 / 50 / 75 百分位）」：
/// - 本益比法：近 4 季 EPS × 本益比
/// - 股利法：最近一年現金股利 × (100 ÷ 殖利率)；殖利率越高價格越便宜，所以便宜價用 75 百分位殖利率
/// - 預估殖利率法：預估股利 × (100 ÷ 隔年殖利率)
/// - 本淨比法：每股淨值 × 本淨比（ROE 下滑時打折）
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
    /// 本淨比法：近一年 ROE ÷ 5 年中位數 ROE 的下限。ROE 下滑時倍數跟著打折（最多打 5 折），上升時不加分。
    public var minROEAdjustment: Double = 0.5
    /// 預估殖利率法：近 3 個月營收年增率最多採計到這個範圍。
    public var minForwardGrowth: Double = 0.7
    public var maxForwardGrowth: Double = 1.3
    /// 現價低於合理價超過這個比例，視為不合常理，需要查證。
    public var maxPlausibleDiscount: Double = 0.5
    /// 單季 EPS 占近 4 季合計超過這個比例，視為可能含一次性獲利。
    public var oneOffEarningsShare: Double = 0.6
    /// 近 3 個月營收 ÷ 去年同期低於這個值，視為營收衰退。
    public var revenueDeclineRatio: Double = 0.85
    /// 歷史少於這麼多週（3 年），信心標為低。
    public var minConfidentSamples: Int = 156
    /// 各方法合理價最高 ÷ 最低超過這個值，信心標為中。
    public var moderateSpread: Double = 1.8
    /// 近 4 季 EPS ÷ 一年前超過這個值（或一年前虧損），視為獲利跳升：歷史本益比不可比，不用本益比法。
    public var earningsJumpRatio: Double = 1.8
    /// 近 4 季 EPS ÷ 一年前低於這個值，視為獲利大減。
    public var earningsDropRatio: Double = 0.6
    /// 標「便宜」的絕對門檻：股票要本益比不超過這個值，或殖利率至少 `minCheapYield`%。
    public var maxCheapPER: Double = 20
    public var minCheapYield: Double = 4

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
        /// 近 3 個月營收 ÷ 去年同期（原始值）
        public var revenueGrowth: Double
        /// 實際採計的營收成長（限制在 `minForwardGrowth`…`maxForwardGrowth`）
        public var appliedGrowth: Double
        /// 預估 EPS = 近 4 季 EPS × 採計的營收成長
        public var forwardEPS: Double
        /// 配發率 = 最近一年現金股利 ÷ 近 4 季 EPS（最多 100%）
        public var payout: Double
        /// 預估股利 = 預估 EPS × 配發率
        public var dividend: Double
    }

    /// 用「營收 → EPS → 配發率」推估下一年度的現金股利。資料不足時回傳 nil。
    ///
    /// 配發率用最近一年：成長股的配息常常跟不上獲利（例如台積電每季小幅調高），
    /// 用過去平均配發率去乘預估 EPS 會高估股利。
    public static func forwardDividend(
        trailingEPS: Double, latestDividend: Double, months: [MonthRevenue], params: ValuationParameters = .standard
    ) -> ForwardDividend? {
        guard trailingEPS > 0, latestDividend > 0, let growth = revenueGrowth(months) else { return nil }
        let applied = Swift.min(Swift.max(growth, params.minForwardGrowth), params.maxForwardGrowth)
        let payout = Swift.min(latestDividend / trailingEPS, 1.0)
        let forwardEPS = trailingEPS * applied
        return ForwardDividend(
            trailingEPS: trailingEPS, revenueGrowth: growth, appliedGrowth: applied,
            forwardEPS: forwardEPS, payout: payout, dividend: forwardEPS * payout
        )
    }

    /// 近 3 個月營收 ÷ 去年同 3 個月（同月份比較，避開淡旺季）。需要最新月份往前連續 3 個月與去年同期的資料。
    public static func revenueGrowth(_ months: [MonthRevenue]) -> Double? {
        let byMonth = Dictionary(months.map { ($0.month, $0.revenue) }, uniquingKeysWith: { _, last in last })
        guard let latest = months.map(\.month).max() else { return nil }
        var current = 0.0, previous = 0.0
        for offset in 0..<3 {
            let month = shiftMonth(latest, by: -offset)
            guard let now = byMonth[month], let last = byMonth[shiftMonth(month, by: -12)], last > 0 else { return nil }
            current += now
            previous += last
        }
        return previous > 0 ? current / previous : nil
    }

    /// "2026-03" 往前 3 個月 → "2025-12"。
    public static func shiftMonth(_ month: String, by offset: Int) -> String {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return month }
        let total = parts[0] * 12 + (parts[1] - 1) + offset
        let year = total / 12, value = total % 12 + 1
        return "\(year)-\(value < 10 ? "0" : "")\(value)"
    }

    /// 只估值股票型 ETF：代號全是數字，或主動式（A 結尾）。
    /// 債券（B、C、D）、槓桿（L）、反向（R）、期貨與商品（U、K）、平衡型（T）的價格由利率、期貨或槓桿決定，不估值。
    public static func isValuedETF(code: String) -> Bool {
        guard let last = code.last else { return false }
        return last.isNumber || last == "A"
    }

    /// 景氣循環產業：獲利跟著景氣大起大落，低點時 ROE 本來就低，本淨比法不依 ROE 打折
    /// （這類股票正是要在景氣低點、本淨比低的時候看）。
    public static let cyclicalIndustries: Set<String> = [
        "航運業", "鋼鐵工業", "塑膠工業", "水泥工業", "造紙工業", "玻璃陶瓷", "橡膠工業", "化學工業", "油電燃氣業",
    ]

    public static func isCyclical(_ industry: String?) -> Bool {
        industry.map(cyclicalIndustries.contains) == true
    }

    /// 本淨比法的 ROE 調整：近一年 ROE（月底取樣的中位數）÷ 5 年中位數，限制在 `minROEAdjustment`…1。
    /// 合理的本淨比由 ROE 決定；獲利能力變差，本淨比本來就該變低，不能拿過去的本淨比來比。
    /// ROE 高於歷史不加分（可能只是景氣高點）。
    public static func roeAdjustment(
        detail: StockDetail, params: ValuationParameters = .standard
    ) -> (factor: Double, recent: Double, median: Double)? {
        guard let roe = detail.roeStats, roe.count >= params.minRatioSamples, roe.p50 > 0 else { return nil }
        let recent = detail.monthly.suffix(12).compactMap { month -> Double? in
            guard let pbr = month.pbr, pbr > 0 else { return nil }
            // 有本淨比但沒有本益比：近 4 季虧損，ROE 視為 0。
            guard let per = month.per, per > 0 else { return 0 }
            return pbr / per * 100
        }
        guard recent.count >= 6 else { return nil }
        let value = median(recent)
        let factor = Swift.min(Swift.max(value / roe.p50, params.minROEAdjustment), 1)
        return (factor, value, roe.p50)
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

    /// 計算一檔股票或 ETF 的合理價。所有方法都無法計算時回傳 nil。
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
        if kind == .etf, !isValuedETF(code: detail.code) { return nil }
        var results: [MethodResult] = []
        // 大盤型 ETF（有成分股基準）只用本益比法：本淨比會被權值股獲利能力的結構變化扭曲，
        // 市值型 ETF 的殖利率本來就低，都不適合判斷貴或便宜。
        let indexETF = kind == .etf && detail.benchmark != nil

        // 本益比法：EPS 太小或本益比忽高忽低時不用。
        // 股票用自己的本益比；大盤型 ETF 用成分股加權本益比（明細裡有 perStats 才會計算）。
        let eps = perToday.flatMap { $0 > 0 ? close / $0 : nil } ?? (kind == .stock ? ttmEPS(detail.quarterlyEPS) : nil)
        // 獲利變化：近 4 季 EPS ÷ 一年前（一年前虧損視為無限大）。
        let epsChange: Double? = {
            guard kind == .stock, let eps, eps > 0, let before = detail.epsYearAgo else { return nil }
            return before > 0 ? eps / before : .infinity
        }()
        // 獲利剛跳升時，歷史本益比來自獲利較低的時期（本益比偏高），拿來乘現在的 EPS 會高估合理價。
        let earningsJump = (epsChange ?? 0) >= params.earningsJumpRatio
        if !earningsJump, let eps, eps > 0, close / eps <= params.maxCurrentPER,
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
        var cashBasis = recentCash.flatMap { cash in
            cash > 0 ? dividendBasis(ttm: cash, dividends: detail.dividends, referenceYear: referenceYear, cap: params.dividendSpikeCap) : nil
        }
        // 最近一年的股利是用去年的獲利配的；獲利下滑時，下一次股利多半跟著減少，所以同比例下修。
        if kind == .stock, var basis = cashBasis, let change = epsChange, change < 1 {
            basis.value *= change
            basis.note = [basis.note, "近 4 季 EPS 比一年前少 \(percentText((1 - change) * 100))，股利同比例下修"]
                .compactMap { $0 }
                .joined(separator: "；")
            cashBasis = basis
        }
        if !indexETF, eligibility.eligible, let basis = cashBasis,
           let yields = detail.yieldStats, yields.count >= params.minRatioSamples,
           yields.p25 > 0, yields.p75 / yields.p25 <= params.maxPERSpread {
            let multiples = ValuationBand(cheap: 100 / yields.p75, fair: 100 / yields.p50, expensive: 100 / yields.p25)
            let note = ["近 5 年殖利率 \(percentText(yields.p75)) / \(percentText(yields.p50)) / \(percentText(yields.p25))", basis.note, eligibility.note]
                .compactMap { $0 }
                .joined(separator: "；")
            results.append(MethodResult(method: .dividend, basis: basis.value, multiples: multiples, band: multiples.scaled(by: basis.value), note: note))
        }

        // 預估殖利率法：營收 → 預估 EPS → × 配發率 → 預估股利 ÷ 自己的「隔年殖利率」歷史。
        // 分子是預估的下一年度股利，分母也要用「當時股價 ÷ 一年後實際公布的股利」，兩邊才對得上；
        // 用一般殖利率（已配股利 ÷ 股價）會把成長多算一年。
        // 金融業的營收含投資損益、波動很大，不適合用營收推估 EPS。
        let isFinancial = industry?.contains("金融") == true
        if kind == .stock, !isFinancial, eligibility.eligible, let eps, eps > 0, close / eps <= params.maxCurrentPER, let basis = cashBasis,
           let forward = forwardDividend(trailingEPS: eps, latestDividend: basis.value, months: detail.monthlyRevenue ?? [], params: params),
           forward.dividend > 0,
           let yields = detail.forwardYieldStats, yields.count >= params.minRatioSamples,
           yields.p25 > 0, yields.p75 / yields.p25 <= params.maxPERSpread {
            let multiples = ValuationBand(cheap: 100 / yields.p75, fair: 100 / yields.p50, expensive: 100 / yields.p25)
            let growth = signedPercent(forward.revenueGrowth - 1)
            let growthText = forward.appliedGrowth == forward.revenueGrowth
                ? "近 3 個月營收年增 \(growth)"
                : "近 3 個月營收年增 \(growth)，最多採計 \(signedPercent(forward.appliedGrowth - 1))"
            let note = "預估 EPS \(rounded(forward.forwardEPS))（近 4 季 \(rounded(forward.trailingEPS)) × \(growthText)）"
                + "；配發率 \(percentText(forward.payout * 100))（最近一年股利 \(rounded(basis.value)) ÷ 近 4 季 EPS）"
                + "；隔年殖利率 \(percentText(yields.p75)) / \(percentText(yields.p50)) / \(percentText(yields.p25))"
            results.append(MethodResult(
                method: .forwardYield, basis: forward.dividend, multiples: multiples,
                band: multiples.scaled(by: forward.dividend), note: note
            ))
        }

        // 本淨比法：ROE 下滑時倍數跟著打折（景氣循環產業除外）。
        if !indexETF, let pbr = pbrToday, pbr > 0,
           let stats = detail.pbrStats, stats.count >= params.minRatioSamples {
            let bookValue = close / pbr
            var multiples = ValuationBand(cheap: stats.p25, fair: stats.p50, expensive: stats.p75)
            var note: String?
            if kind == .stock, !isCyclical(industry), let roe = roeAdjustment(detail: detail, params: params), roe.factor < 1 {
                multiples = multiples.scaled(by: roe.factor)
                note = "近一年 ROE 約 \(percentText(roe.recent))，低於 5 年中位數 \(percentText(roe.median))，本淨比倍數 × \(rounded(roe.factor))"
            }
            results.append(MethodResult(method: .pbr, basis: bookValue, multiples: multiples, band: multiples.scaled(by: bookValue), note: note))
        }

        guard !results.isEmpty else { return nil }
        let votes = compositeVotes(results)
        let band = ValuationBand(
            cheap: median(votes.map(\.cheap)),
            fair: median(votes.map(\.fair)),
            expensive: median(votes.map(\.expensive))
        )
        guard band.fair > 0 else { return nil }

        let fairs = results.map(\.band.fair)
        let spread = (fairs.max() ?? 0) / Swift.max(fairs.min() ?? 1, .leastNonzeroMagnitude)
        let relative = spread > params.maxMethodSpread ? .divergent : label(close: close, band: band)
        let yieldToday = dividendPerShareToday.map { $0 / close * 100 } ?? detail.cashDividendTTM.map { $0 / close * 100 }
        let (label, labelNote) = anchoredLabel(relative, kind: kind, per: perToday, dividendYield: yieldToday, params: params)
        let discount = (band.fair - close) / band.fair
        let confidence = confidence(kind: kind, methods: results, spread: spread, indexETF: indexETF, detail: detail, params: params)

        return Valuation(
            methods: results,
            band: band,
            label: label,
            discount: discount,
            spread: spread,
            warnings: warnings(
                kind: kind, label: label, discount: discount, perToday: perToday, pbrToday: pbrToday,
                epsChange: epsChange, detail: detail, params: params
            ),
            confidence: confidence.level,
            confidenceNote: confidence.note,
            labelNote: labelNote
        )
    }

    /// 絕對門檻：「便宜」不能只是比自己的歷史便宜。股票的本益比要不超過 20 倍，或殖利率至少 4%，
    /// 否則改標「合理偏低」。例如本益比 30 倍的股票，只因為歷史中位數 45 倍就被叫便宜，並不合理。
    public static func anchoredLabel(
        _ label: ValuationLabel, kind: SecurityKind, per: Double?, dividendYield: Double?,
        params: ValuationParameters = .standard
    ) -> (label: ValuationLabel, note: String?) {
        guard label == .cheap, kind == .stock else { return (label, nil) }
        if let per, per > 0, per <= params.maxCheapPER { return (label, nil) }
        if let dividendYield, dividendYield >= params.minCheapYield { return (label, nil) }
        let perText = per.flatMap { $0 > 0 ? "本益比 \(rounded($0)) 倍" : nil } ?? "近 4 季虧損"
        let yieldText = dividendYield.map { "殖利率 \(percentText($0))" } ?? "沒有配息"
        return (.fairLow, "比自己的歷史便宜，但\(perText)、\(yieldText)都不算低（便宜的門檻：本益比 \(Int(params.maxCheapPER)) 倍以下或殖利率 \(Int(params.minCheapYield))% 以上），所以標合理偏低")
    }

    /// 綜合價位的「票」：股利法與預估殖利率法都以同一筆配息為基礎，兩者都有時合併成一票（平均），
    /// 避免同一個數字在中位數裡算兩次。
    public static func compositeVotes(_ results: [MethodResult]) -> [ValuationBand] {
        guard let dividend = results.first(where: { $0.method == .dividend }),
              let forward = results.first(where: { $0.method == .forwardYield }) else { return results.map(\.band) }
        let merged = ValuationBand(
            cheap: (dividend.band.cheap + forward.band.cheap) / 2,
            fair: (dividend.band.fair + forward.band.fair) / 2,
            expensive: (dividend.band.expensive + forward.band.expensive) / 2
        )
        return results.compactMap { result in
            switch result.method {
            case .dividend: return merged
            case .forwardYield: return nil
            default: return result.band
            }
        }
    }

    /// 看起來便宜（便宜或合理偏低）時，檢查便宜是不是假象。
    ///
    /// 用到的財報數字（近 4 季 EPS、上一季淨值、去年股利）都落後股價：股價因前景變差下跌時，
    /// 各方法會一起說便宜，直到財報追上來。所以另外看虧損、一次性獲利、ROE 與月營收。
    public static func warnings(
        kind: SecurityKind, label: ValuationLabel, discount: Double, perToday: Double?, pbrToday: Double?,
        epsChange: Double? = nil, detail: StockDetail, params: ValuationParameters = .standard
    ) -> [ValuationWarning] {
        guard label == .cheap || label == .fairLow else { return [] }
        var result: [ValuationWarning] = []

        if let change = epsChange {
            if change >= params.earningsJumpRatio {
                let text = change.isFinite ? "近 4 季 EPS 是一年前的 \(rounded(change)) 倍" : "一年前還在虧損，近 4 季轉為獲利"
                result.append(ValuationWarning(.earningsJump, "\(text)：歷史本益比來自獲利較低的時期，不能直接比，本益比法不採用；也要確認獲利能不能持續"))
            } else if change <= params.earningsDropRatio {
                result.append(ValuationWarning(.earningsDrop, "近 4 季 EPS 比一年前少 \(percentText((1 - change) * 100))：去年的股利可能會砍，便宜可能只是反映獲利下滑"))
            }
        }

        if kind == .stock {
            if let per = perToday, per > 0 {
                let quarters = Array(detail.quarterlyEPS.suffix(4))
                if quarters.count == 4 {
                    let recent = quarters[2].eps + quarters[3].eps
                    if recent < 0 {
                        result.append(ValuationWarning(.recentLoss, "最近兩季合計 EPS \(rounded(recent)) 元，近 4 季 EPS 高估了目前的獲利"))
                    }
                    let total = quarters.reduce(0) { $0 + $1.eps }
                    if total > 0, let top = quarters.max(by: { $0.eps < $1.eps }), top.eps > total * params.oneOffEarningsShare {
                        result.append(ValuationWarning(
                            .oneOffEarnings,
                            "\(top.period) 單季 EPS \(rounded(top.eps)) 元，占近 4 季的 \(percentText(top.eps / total * 100))，可能含一次性收益（或營收認列集中），本益比偏低不代表便宜"
                        ))
                    }
                }
                if let pbr = pbrToday, pbr > 0,
                   let roe = detail.roeStats, roe.count >= params.minRatioSamples, roe.p50 > 0 {
                    let current = pbr / per * 100
                    if current < roe.p50 * params.valueTrapROERatio {
                        result.append(ValuationWarning(.valueTrap, "獲利能力下滑：ROE 約 \(percentText(current))，5 年中位數 \(percentText(roe.p50))，留意價值陷阱"))
                    }
                }
            } else {
                result.append(ValuationWarning(.loss, "近 4 季虧損，只靠淨值或股利估值，留意價值陷阱"))
            }
            if let growth = revenueGrowth(detail.monthlyRevenue ?? []), growth < params.revenueDeclineRatio {
                result.append(ValuationWarning(
                    .revenueDecline,
                    "近 3 個月營收比去年同期少 \(percentText((1 - growth) * 100))，財報數字還沒完全反映，便宜可能是假象"
                ))
            }
        }

        if discount > params.maxPlausibleDiscount {
            result.append(ValuationWarning(
                .needsReview,
                "現價比合理價低 \(percentText(discount * 100))，差距大到不合常理：常見原因是基本面劇變，或減資、大額配發後淨值還沒更新，請先查證"
            ))
        }
        return result
    }

    /// 估值信心：歷史太短或只能用本淨比法為低；只用一種方法、ETF 只看配息、或各方法差距偏大為中。
    public static func confidence(
        kind: SecurityKind, methods: [MethodResult], spread: Double, indexETF: Bool,
        detail: StockDetail, params: ValuationParameters = .standard
    ) -> (level: ValuationConfidence, note: String?) {
        let weeks = methods.compactMap { result -> Int? in
            switch result.method {
            case .per: return detail.perStats?.count
            case .dividend: return detail.yieldStats?.count
            case .forwardYield: return detail.forwardYieldStats?.count
            case .pbr: return detail.pbrStats?.count
            }
        }.max() ?? 0
        if weeks < params.minConfidentSamples {
            return (.low, "歷史只有 \(weeks) 週（未滿 3 年），倍數分布可能偏向上市初期")
        }
        if kind == .stock, methods.map(\.method) == [.pbr] {
            return (.low, "只能用本淨比法（本益比忽高忽低、配息不穩定或虧損），本淨比無法反映獲利變化")
        }
        if kind == .etf, !indexETF {
            return (.medium, "ETF 只用自己的配息殖利率估值：配息可能含收益平準金，配息政策也會調整，僅供參考")
        }
        if methods.count == 1, !indexETF {
            return (.medium, "只用 1 種方法")
        }
        if spread > params.moderateSpread {
            return (.medium, "各方法合理價相差 \(rounded(spread)) 倍")
        }
        return (.high, nil)
    }

    static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    static func signedPercent(_ ratio: Double) -> String {
        (ratio >= 0 ? "+" : "") + percentText(ratio * 100)
    }
}
