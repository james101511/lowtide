import Foundation

/// 股票或 ETF。
public enum SecurityKind: String, Codable, Sendable, CaseIterable {
    case stock
    case etf

    public var title: String {
        switch self {
        case .stock: return "股票"
        case .etf: return "ETF"
        }
    }
}

/// 上市（證交所）或上櫃（櫃買中心）。
public enum Market: String, Codable, Sendable {
    case twse
    case tpex

    public var title: String {
        switch self {
        case .twse: return "上市"
        case .tpex: return "上櫃"
        }
    }
}

/// 便宜 / 合理 / 昂貴三個價位（或三個倍數）。
public struct ValuationBand: Codable, Hashable, Sendable {
    public var cheap: Double
    public var fair: Double
    public var expensive: Double

    public init(cheap: Double, fair: Double, expensive: Double) {
        self.cheap = cheap
        self.fair = fair
        self.expensive = expensive
    }

    public func scaled(by factor: Double) -> ValuationBand {
        ValuationBand(cheap: cheap * factor, fair: fair * factor, expensive: expensive * factor)
    }
}

public enum ValuationMethod: String, Codable, Sendable, CaseIterable {
    case per
    case dividend
    case forwardYield
    case pbr

    public var title: String {
        switch self {
        case .per: return "本益比法"
        case .dividend: return "股利法"
        case .forwardYield: return "預估殖利率法"
        case .pbr: return "本淨比法"
        }
    }

    /// 公式中「基礎數字」的名稱。
    public var basisTitle: String {
        switch self {
        case .per: return "近 4 季 EPS（收盤價 ÷ 本益比）"
        case .dividend: return "最近一年現金股利（上限為近 3 年平均 × 1.3）"
        case .forwardYield: return "預估股利（預估 EPS × 配發率）"
        case .pbr: return "每股淨值"
        }
    }

    /// 公式中「倍數」的名稱。
    public var multipleTitle: String {
        switch self {
        case .per: return "近 5 年本益比（25 / 50 / 75 百分位，每週取樣）"
        case .dividend: return "倍數（100 ÷ 近 5 年殖利率 75 / 50 / 25 百分位）"
        case .forwardYield: return "倍數（100 ÷ 近 5 年「隔年殖利率」75 / 50 / 25 百分位）"
        case .pbr: return "近 5 年本淨比（25 / 50 / 75 百分位；ROE 下滑時打折）"
        }
    }
}

/// 單一估值方法的結果：價位 = 基礎數字 × 倍數。
public struct MethodResult: Codable, Hashable, Sendable {
    public var method: ValuationMethod
    public var basis: Double
    public var multiples: ValuationBand
    public var band: ValuationBand
    public var note: String?

    public init(method: ValuationMethod, basis: Double, multiples: ValuationBand, band: ValuationBand, note: String? = nil) {
        self.method = method
        self.basis = basis
        self.multiples = multiples
        self.band = band
        self.note = note
    }
}

public enum ValuationLabel: String, Codable, Sendable, CaseIterable {
    case cheap
    case fairLow
    case fairHigh
    case expensive
    /// 各方法算出的合理價差距太大，不下結論。
    case divergent

    public var title: String {
        switch self {
        case .cheap: return "便宜"
        case .fairLow: return "合理偏低"
        case .fairHigh: return "合理偏高"
        case .expensive: return "昂貴"
        case .divergent: return "估值分歧"
        }
    }

    /// 四個價位區間（不含「估值分歧」）。
    public static let zones: [ValuationLabel] = [.cheap, .fairLow, .fairHigh, .expensive]
}

/// 估值警示：看起來便宜，但便宜可能是假象。
public struct ValuationWarning: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// 近 4 季虧損
        case loss
        /// 近 4 季賺錢，但最近兩季合計虧損
        case recentLoss
        /// 單季獲利占近 4 季大半，可能含一次性收益
        case oneOffEarnings
        /// ROE 明顯低於 5 年中位數
        case valueTrap
        /// 近 3 個月營收明顯衰退
        case revenueDecline
        /// 折價大到不合常理：基本面劇變或資料落差
        case needsReview
        /// 近 4 季 EPS 比一年前大增：歷史本益比來自獲利較低的時期，不能直接比
        case earningsJump
        /// 近 4 季 EPS 比一年前大減：去年的股利可能會砍
        case earningsDrop

        /// 列表上的短標籤。
        public var title: String {
            switch self {
            case .loss: return "虧損"
            case .recentLoss: return "近期虧損"
            case .oneOffEarnings: return "一次性獲利"
            case .valueTrap: return "獲利衰退"
            case .revenueDecline: return "營收衰退"
            case .needsReview: return "需查證"
            case .earningsJump: return "獲利跳升"
            case .earningsDrop: return "獲利大減"
            }
        }
    }

    public var kind: Kind
    public var message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
}

/// 估值信心：方法數量、歷史長短、各方法是否一致。
public enum ValuationConfidence: String, Codable, Sendable, CaseIterable {
    case high
    case medium
    case low

    public var title: String {
        switch self {
        case .high: return "高"
        case .medium: return "中"
        case .low: return "低"
        }
    }
}

/// 綜合估值：各方法價位的中位數。
public struct Valuation: Codable, Hashable, Sendable {
    public var methods: [MethodResult]
    public var band: ValuationBand
    public var label: ValuationLabel
    /// 折價率 =（合理價 − 現價）÷ 合理價；正值代表低於合理價。
    public var discount: Double
    /// 各方法合理價的最高 ÷ 最低；只有一種方法時為 1。
    public var spread: Double?
    /// 看起來便宜時的警示（虧損、一次性獲利、獲利或營收衰退、折價不合常理）；沒有時為 nil。
    public var warnings: [ValuationWarning]?
    public var confidence: ValuationConfidence?
    /// 信心不是「高」的原因。
    public var confidenceNote: String?
    /// 標籤的補充說明，例如相對歷史便宜、但本益比與殖利率都不算便宜而改標合理偏低。
    public var labelNote: String?

    public init(
        methods: [MethodResult], band: ValuationBand, label: ValuationLabel, discount: Double,
        spread: Double? = nil, warnings: [ValuationWarning]? = nil,
        confidence: ValuationConfidence? = nil, confidenceNote: String? = nil, labelNote: String? = nil
    ) {
        self.methods = methods
        self.band = band
        self.label = label
        self.discount = discount
        self.spread = spread
        self.warnings = warnings.flatMap { $0.isEmpty ? nil : $0 }
        self.confidence = confidence
        self.confidenceNote = confidenceNote
        self.labelNote = labelNote
    }

    public var allWarnings: [ValuationWarning] { warnings ?? [] }

    /// 結論明確、沒有警示、信心不是低：才列入「低於合理價」的排行。
    public var isReliable: Bool { isConclusive && allWarnings.isEmpty && confidence != .low }

    /// 估值分歧時不給結論，也不列入「低於合理價」的排行與篩選。
    public var isConclusive: Bool { label != .divergent }

    public func result(for method: ValuationMethod) -> MethodResult? {
        methods.first { $0.method == method }
    }
}

/// `stocks.json` 裡的一列：全市場摘要。
public struct StockSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String { code }

    public var code: String
    public var name: String
    public var market: Market
    public var kind: SecurityKind
    public var industry: String?
    public var close: Double
    public var change: Double
    /// 成交股數。
    public var volume: Double
    public var per: Double?
    public var pbr: Double?
    /// 殖利率（%）。
    public var dividendYield: Double?
    public var epsTTM: Double?
    public var consecutiveDividendYears: Int?
    public var valuation: Valuation?
    /// 單檔明細最後更新日期（yyyy-MM-dd）；nil 代表尚未回補。
    public var detailUpdatedAt: String?

    public init(
        code: String, name: String, market: Market, kind: SecurityKind, industry: String?,
        close: Double, change: Double, volume: Double,
        per: Double?, pbr: Double?, dividendYield: Double?, epsTTM: Double?,
        consecutiveDividendYears: Int?, valuation: Valuation?, detailUpdatedAt: String?
    ) {
        self.code = code
        self.name = name
        self.market = market
        self.kind = kind
        self.industry = industry
        self.close = close
        self.change = change
        self.volume = volume
        self.per = per
        self.pbr = pbr
        self.dividendYield = dividendYield
        self.epsTTM = epsTTM
        self.consecutiveDividendYears = consecutiveDividendYears
        self.valuation = valuation
        self.detailUpdatedAt = detailUpdatedAt
    }
}

extension StockSummary {
    /// 「今日最低估」的排序分數 = 折價率（最多算到 35%）+ 盈餘殖利率（1 ÷ 本益比）+ 現金殖利率。
    /// 只給低於合理價、沒有警示的；股票要信心高，ETF 信心中以上。
    /// 不直接用最大折價排序：回測裡折價最深的一群表現最差（多半是基本面出事）。
    public var valueScore: Double? {
        guard let valuation, valuation.isReliable, valuation.discount > 0,
              kind == .etf || valuation.confidence == .high else { return nil }
        let earningsYield = per.map { $0 > 0 ? 1 / $0 : 0 } ?? 0
        return Swift.min(valuation.discount, 0.35) + earningsYield + (dividendYield ?? 0) / 100
    }
}

/// `stocks.json` 整份檔案。
public struct MarketSnapshot: Codable, Sendable {
    /// 資料（交易）日期，yyyy-MM-dd。
    public var date: String
    /// 批次產生時間，ISO 8601。
    public var generatedAt: String
    public var stocks: [StockSummary]

    public init(date: String, generatedAt: String, stocks: [StockSummary]) {
        self.date = date
        self.generatedAt = generatedAt
        self.stocks = stocks
    }
}

/// `meta.json`：批次狀態。
public struct BatchMeta: Codable, Sendable {
    public var date: String
    public var generatedAt: String
    public var stockCount: Int
    public var valuedCount: Int
    public var detailCount: Int
    public var refreshedThisRun: Int
    public var notes: [String]

    public init(date: String, generatedAt: String, stockCount: Int, valuedCount: Int, detailCount: Int, refreshedThisRun: Int, notes: [String]) {
        self.date = date
        self.generatedAt = generatedAt
        self.stockCount = stockCount
        self.valuedCount = valuedCount
        self.detailCount = detailCount
        self.refreshedThisRun = refreshedThisRun
        self.notes = notes
    }
}

public struct QuarterEPS: Codable, Hashable, Sendable {
    /// 例如 "2026Q3"。
    public var period: String
    /// 單季 EPS（元）。
    public var eps: Double
    /// 單季營收（元）。
    public var revenue: Double?

    public init(period: String, eps: Double, revenue: Double? = nil) {
        self.period = period
        self.eps = eps
        self.revenue = revenue
    }

    public var year: Int? { Int(period.prefix(4)) }
}

public struct DividendYear: Codable, Hashable, Sendable {
    /// 除權息日所在的西元年。
    public var year: Int
    /// 現金股利合計（元）。
    public var cash: Double
    /// 股票股利合計（元）。
    public var stock: Double
    /// 當年配息次數。
    public var payments: Int

    public init(year: Int, cash: Double, stock: Double, payments: Int) {
        self.year = year
        self.cash = cash
        self.stock = stock
        self.payments = payments
    }
}

/// 月營收。
public struct MonthRevenue: Codable, Hashable, Sendable {
    /// yyyy-MM
    public var month: String
    /// 營收（元）
    public var revenue: Double

    public init(month: String, revenue: Double) {
        self.month = month
        self.revenue = revenue
    }
}

/// 本益比或本淨比的歷史分布。
public struct RatioStats: Codable, Hashable, Sendable {
    public var p25: Double
    public var p50: Double
    public var p75: Double
    public var min: Double
    public var max: Double
    public var count: Int
    public var from: String
    public var to: String

    public init(p25: Double, p50: Double, p75: Double, min: Double, max: Double, count: Int, from: String, to: String) {
        self.p25 = p25
        self.p50 = p50
        self.p75 = p75
        self.min = min
        self.max = max
        self.count = count
        self.from = from
        self.to = to
    }
}

/// 每月月底的本益比與本淨比，給之後的河流圖使用。
public struct MonthlyRatio: Codable, Hashable, Sendable {
    /// yyyy-MM
    public var month: String
    public var per: Double?
    public var pbr: Double?

    public init(month: String, per: Double?, pbr: Double?) {
        self.month = month
        self.per = per
        self.pbr = pbr
    }
}

/// `stocks/<代號>.json`：單檔明細。
public struct StockDetail: Codable, Hashable, Sendable {
    public var code: String
    public var name: String
    public var kind: SecurityKind
    /// 明細最後更新日期，yyyy-MM-dd。
    public var updatedAt: String
    /// 單季 EPS，由舊到新。
    public var quarterlyEPS: [QuarterEPS]
    /// 每年股利，由舊到新。
    public var dividends: [DividendYear]
    /// 最近 12 個月現金股利合計。
    public var cashDividendTTM: Double?
    public var latestExDividendDate: String?
    public var perStats: RatioStats?
    public var pbrStats: RatioStats?
    /// 近 5 年每日殖利率（%）的分布。
    public var yieldStats: RatioStats?
    /// 近 5 年 ROE（%，= 本淨比 ÷ 本益比）的分布，用來判斷獲利能力是否下滑。
    public var roeStats: RatioStats?
    /// 「隔年殖利率」（%）的分布：一年後公布的每股股利 ÷ 當時股價。預估殖利率法用。
    public var forwardYieldStats: RatioStats?
    /// 約一年前的近 4 季 EPS（官方本益比反推；當時虧損為 0）。用來判斷獲利是否剛跳升或腰斬。
    public var epsYearAgo: Double?
    /// ETF 的本益比、本淨比用哪一組成分股估算（例如「台灣 50 成分股」）。
    public var benchmark: String?
    public var monthly: [MonthlyRatio]
    /// 例如股票分割已調整的說明。
    public var adjustmentNote: String?
    /// EPS 最後更新日期（EPS 只用於顯示，逐檔慢慢補）。
    public var epsUpdatedAt: String?
    /// 近 51 個月營收（元），由舊到新；官方全市場月營收。
    public var monthlyRevenue: [MonthRevenue]?
    /// 明細格式版本；舊版會在下次批次優先重新回補。
    public var schemaVersion: Int?

    public static let currentSchemaVersion = 6

    public init(
        code: String, name: String, kind: SecurityKind, updatedAt: String,
        quarterlyEPS: [QuarterEPS], dividends: [DividendYear], cashDividendTTM: Double?,
        latestExDividendDate: String?, perStats: RatioStats?, pbrStats: RatioStats?,
        yieldStats: RatioStats? = nil, roeStats: RatioStats? = nil, forwardYieldStats: RatioStats? = nil, epsYearAgo: Double? = nil, benchmark: String? = nil,
        monthly: [MonthlyRatio], adjustmentNote: String? = nil,
        epsUpdatedAt: String? = nil, monthlyRevenue: [MonthRevenue]? = nil,
        schemaVersion: Int? = StockDetail.currentSchemaVersion
    ) {
        self.code = code
        self.name = name
        self.kind = kind
        self.updatedAt = updatedAt
        self.quarterlyEPS = quarterlyEPS
        self.dividends = dividends
        self.cashDividendTTM = cashDividendTTM
        self.latestExDividendDate = latestExDividendDate
        self.perStats = perStats
        self.pbrStats = pbrStats
        self.yieldStats = yieldStats
        self.roeStats = roeStats
        self.forwardYieldStats = forwardYieldStats
        self.epsYearAgo = epsYearAgo
        self.benchmark = benchmark
        self.monthly = monthly
        self.adjustmentNote = adjustmentNote
        self.epsUpdatedAt = epsUpdatedAt
        self.monthlyRevenue = monthlyRevenue
        self.schemaVersion = schemaVersion
    }

    /// 年度 EPS：只計算四季都齊全的年度，由舊到新。
    public var annualEPS: [(year: Int, eps: Double)] {
        var byYear: [Int: [Double]] = [:]
        for quarter in quarterlyEPS {
            guard let year = quarter.year else { continue }
            byYear[year, default: []].append(quarter.eps)
        }
        return byYear
            .filter { $0.value.count == 4 }
            .map { (year: $0.key, eps: $0.value.reduce(0, +)) }
            .sorted { $0.year < $1.year }
    }
}
