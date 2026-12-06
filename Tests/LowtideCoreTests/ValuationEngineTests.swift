import XCTest
@testable import LowtideCore

final class ValuationEngineTests: XCTestCase {
    private func detail(
        kind: SecurityKind = .stock,
        eps: [Double] = [],
        dividends: [DividendYear] = [],
        cashTTM: Double? = nil,
        perStats: RatioStats? = nil,
        pbrStats: RatioStats? = nil,
        yieldStats: RatioStats? = nil
    ) -> StockDetail {
        StockDetail(
            code: "1234", name: "測試", kind: kind, updatedAt: "2026-12-01",
            quarterlyEPS: eps.enumerated().map { QuarterEPS(period: "2025Q\($0.offset % 4 + 1)", eps: $0.element) },
            dividends: dividends, cashDividendTTM: cashTTM, latestExDividendDate: nil,
            perStats: perStats, pbrStats: pbrStats, yieldStats: yieldStats, monthly: []
        )
    }

    private func stats(_ p25: Double, _ p50: Double, _ p75: Double, count: Int = 1000) -> RatioStats {
        RatioStats(p25: p25, p50: p50, p75: p75, min: p25 / 2, max: p75 * 2, count: count, from: "2021-12-01", to: "2026-12-01")
    }

    private func paid(_ years: ClosedRange<Int>, cash: Double = 5) -> [DividendYear] {
        years.map { DividendYear(year: $0, cash: cash, stock: 0, payments: 1) }
    }

    // MARK: 基本工具

    func testPercentileInterpolates() {
        XCTAssertEqual(ValuationEngine.percentile([1, 2, 3, 4, 5], 0.5), 3)
        XCTAssertEqual(ValuationEngine.percentile([1, 2, 3, 4], 0.5), 2.5)
        XCTAssertEqual(ValuationEngine.percentile([10], 0.25), 10)
        XCTAssertNil(ValuationEngine.percentile([], 0.5))
    }

    func testStatsIgnoresNonPositive() {
        let result = ValuationEngine.stats([0, -5, 10, 20, 30], from: "a", to: "b")
        XCTAssertEqual(result?.count, 3)
        XCTAssertEqual(result?.p50, 20)
    }

    func testTTMNeedsFourQuarters() {
        XCTAssertNil(ValuationEngine.ttmEPS([QuarterEPS(period: "2026Q1", eps: 1)]))
        let quarters = [1.0, 2, 3, 4, 5].enumerated().map { QuarterEPS(period: "q\($0.offset)", eps: $0.element) }
        XCTAssertEqual(ValuationEngine.ttmEPS(quarters), 14)
    }

    func testConsecutiveDividendYears() {
        let years = [2019, 2021, 2022, 2023, 2024, 2025].map { DividendYear(year: $0, cash: 1, stock: 0, payments: 1) }
        XCTAssertEqual(ValuationEngine.consecutiveDividendYears(years, referenceYear: 2026), 5)
    }

    func testLabels() {
        let band = ValuationBand(cheap: 80, fair: 100, expensive: 130)
        XCTAssertEqual(ValuationEngine.label(close: 80, band: band), .cheap)
        XCTAssertEqual(ValuationEngine.label(close: 95, band: band), .fairLow)
        XCTAssertEqual(ValuationEngine.label(close: 120, band: band), .fairHigh)
        XCTAssertEqual(ValuationEngine.label(close: 131, band: band), .expensive)
    }

    // MARK: 配息穩定度

    func testStockDividendAllowsOneMissingYear() {
        let years = [2021, 2022, 2023, 2025].map { DividendYear(year: $0, cash: 2, stock: 0, payments: 1) }
        XCTAssertTrue(ValuationEngine.dividendEligibility(dividends: years, kind: .stock, referenceYear: 2026, years: 5).eligible)
    }

    func testStockDividendSkipsTwoMissingYears() {
        let years = [2021, 2023, 2025].map { DividendYear(year: $0, cash: 2, stock: 0, payments: 1) }
        XCTAssertFalse(ValuationEngine.dividendEligibility(dividends: years, kind: .stock, referenceYear: 2026, years: 5).eligible)
    }

    func testYoungETFIsEligibleWithNote() {
        let result = ValuationEngine.dividendEligibility(dividends: paid(2024...2025), kind: .etf, referenceYear: 2026, years: 5)
        XCTAssertTrue(result.eligible)
        XCTAssertNotNil(result.note)
    }

    func testETFWithOnlyCurrentYearDividendIsNotEligible() {
        let result = ValuationEngine.dividendEligibility(dividends: paid(2026...2026), kind: .etf, referenceYear: 2026, years: 5)
        XCTAssertFalse(result.eligible)
    }

    // MARK: 估值

    func testDividendMethodUsesOwnYieldHistory() throws {
        // 近 12 個月配 2 元；殖利率歷史 75 / 50 / 25 百分位 = 5% / 4% / 2.5%
        // → 便宜 40、合理 50、昂貴 80
        let d = detail(kind: .etf, dividends: paid(2021...2025, cash: 2), cashTTM: 2, yieldStats: stats(2.5, 4, 5))
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .etf, close: 45, pbrToday: nil, detail: d, referenceYear: 2026))
        let dividend = try XCTUnwrap(valuation.result(for: .dividend))
        XCTAssertEqual(dividend.band.cheap, 40, accuracy: 1e-9)
        XCTAssertEqual(dividend.band.fair, 50, accuracy: 1e-9)
        XCTAssertEqual(dividend.band.expensive, 80, accuracy: 1e-9)
        XCTAssertEqual(valuation.label, .fairLow)
    }

    func testLowYieldGrowthStockIsNotPunishedByDividendMethod() throws {
        // 殖利率長年只有 1% 的成長股：現價 1000、近 12 個月配 10 元 → 合理價約 1000，不會被固定倍數壓成 200。
        let d = detail(dividends: paid(2021...2025, cash: 8), cashTTM: 10, yieldStats: stats(0.8, 1, 1.3))
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 1000, pbrToday: nil, detail: d, referenceYear: 2026))
        XCTAssertEqual(valuation.band.fair, 1000, accuracy: 1e-9)
    }

    func testDividendSpikeIsCapped() {
        // 過去 3 年每年配 2 元，近 12 個月暴增到 4 元 → 以 2 × 1.3 = 2.6 計算
        let basis = ValuationEngine.dividendBasis(ttm: 4, dividends: paid(2023...2025, cash: 2), referenceYear: 2026, cap: 1.3)
        XCTAssertEqual(basis.value, 2.6, accuracy: 1e-9)
        XCTAssertNotNil(basis.note)
        let normal = ValuationEngine.dividendBasis(ttm: 2.4, dividends: paid(2023...2025, cash: 2), referenceYear: 2026, cap: 1.3)
        XCTAssertEqual(normal.value, 2.4)
        XCTAssertNil(normal.note)
    }

    func testErraticDividendSkipsDividendMethod() {
        // 殖利率 75 / 25 百分位差 8 倍（配息忽多忽少）→ 不用股利法
        let d = detail(kind: .etf, dividends: paid(2021...2025, cash: 2), cashTTM: 2, yieldStats: stats(0.5, 2, 4))
        XCTAssertNil(ValuationEngine.evaluate(kind: .etf, close: 30, pbrToday: nil, detail: d, referenceYear: 2026))
    }

    func testCompositeIsMedianOfThreeMethods() throws {
        let d = detail(
            eps: [2.5, 2.5, 2.5, 2.5],                  // TTM 10 → 本益比法 100 / 120 / 150
            dividends: paid(2021...2025), cashTTM: 5,   // 殖利率 6.25% / 5% / 3.125% → 80 / 100 / 160
            perStats: stats(10, 12, 15),
            pbrStats: stats(1, 1.5, 2),                 // 淨值 100 / 1.25 = 80 → 80 / 120 / 160
            yieldStats: stats(3.125, 5, 6.25)
        )
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 100, pbrToday: 1.25, detail: d, referenceYear: 2026))
        XCTAssertEqual(valuation.methods.map(\.method), [.per, .dividend, .pbr])
        XCTAssertEqual(valuation.band.cheap, 80, accuracy: 1e-9)
        XCTAssertEqual(valuation.band.fair, 120, accuracy: 1e-9)
        XCTAssertEqual(valuation.band.expensive, 160, accuracy: 1e-9)
        XCTAssertEqual(valuation.label, .fairLow)
        XCTAssertEqual(valuation.discount, 20.0 / 120, accuracy: 1e-9)
        XCTAssertEqual(valuation.spread ?? 0, 1.2, accuracy: 1e-9)
    }

    func testMethodsThatDisagreeAreMarkedDivergent() throws {
        // 本益比法合理價 300、本淨比法 60 → 差 5 倍
        let d = detail(eps: [5, 5, 5, 5], perStats: stats(12, 15, 18), pbrStats: stats(0.5, 0.6, 0.7))
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 100, pbrToday: 1, detail: d, referenceYear: 2026))
        XCTAssertEqual(valuation.label, .divergent)
        XCTAssertFalse(valuation.isConclusive)
    }

    func testVolatilePERSkipsPERMethod() {
        // 本益比 75 / 25 百分位差 5 倍（景氣循環股）→ 不用本益比法；沒有其他方法 → 無估值。
        let d = detail(eps: [1, 1, 1, 1], perStats: stats(5, 15, 25))
        XCTAssertNil(ValuationEngine.evaluate(kind: .stock, close: 50, pbrToday: nil, detail: d, referenceYear: 2026))
    }

    func testTinyEPSSkipsPERMethod() {
        // 近 4 季 EPS 0.1、股價 50 → 目前本益比 500，不用本益比法。
        let d = detail(eps: [0.025, 0.025, 0.025, 0.025], perStats: stats(10, 12, 15))
        XCTAssertNil(ValuationEngine.evaluate(kind: .stock, close: 50, pbrToday: nil, detail: d, referenceYear: 2026))
    }

    func testTodayPERImpliesEPS() throws {
        // 收盤 120、今日本益比 12 → 近 4 季 EPS 10 → 本益比法 100 / 120 / 150（不需要季 EPS 明細）
        let d = detail(perStats: stats(10, 12, 15))
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 120, perToday: 12, pbrToday: nil, detail: d, referenceYear: 2026))
        XCTAssertEqual(valuation.band.fair, 120, accuracy: 1e-9)
    }

    func testStockDividendUsesOfficialDividendPerShare() throws {
        let d = detail(dividends: paid(2021...2025, cash: 2), cashTTM: 1, yieldStats: stats(2.5, 4, 5))
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 50, pbrToday: nil, dividendPerShareToday: 2, detail: d, referenceYear: 2026
        ))
        XCTAssertEqual(valuation.band.fair, 50, accuracy: 1e-9)   // 2 ÷ 4%
    }

    func testLossMakingStockSkipsPER() {
        let d = detail(eps: [-1, -1, 0.5, 0.2], perStats: stats(10, 12, 15))
        XCTAssertNil(ValuationEngine.evaluate(kind: .stock, close: 50, pbrToday: nil, detail: d, referenceYear: 2026))
    }

    func testTooLittleHistorySkipsRatioMethods() {
        let d = detail(eps: [1, 1, 1, 1], perStats: stats(10, 12, 15, count: 30))
        XCTAssertNil(ValuationEngine.evaluate(kind: .stock, close: 50, pbrToday: nil, detail: d, referenceYear: 2026))
    }

    func testETFIgnoresPERAndPBR() throws {
        // 一般 ETF 沒有成分股本益比資料（perStats 為 nil）：只用股利法，季 EPS 也不會被拿來用。
        let d = detail(kind: .etf, eps: [1, 1, 1, 1], dividends: paid(2021...2025, cash: 2), cashTTM: 2, yieldStats: stats(2.5, 4, 5))
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .etf, close: 30, pbrToday: 1, detail: d, referenceYear: 2026))
        XCTAssertEqual(valuation.methods.map(\.method), [.dividend])
    }

    func testIndexETFUsesConstituentPEROnly() throws {
        // 大盤型 ETF：成分股加權本益比今天 20、歷史 15 / 18 / 22 → 價位 = 收盤 × 倍數 ÷ 20
        // 本淨比與股利法都不用。
        var d = detail(kind: .etf, dividends: paid(2021...2025, cash: 2), cashTTM: 2,
                       perStats: stats(15, 18, 22), pbrStats: stats(1.8, 2, 2.4), yieldStats: stats(2.5, 4, 5))
        d.benchmark = "台灣 50 成分股"
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .etf, close: 100, perToday: 20, pbrToday: 2.5, detail: d, referenceYear: 2026))
        XCTAssertEqual(valuation.methods.map(\.method), [.per])
        XCTAssertEqual(valuation.band.fair, 90, accuracy: 1e-9)
        XCTAssertNil(valuation.warning)
    }

    func testValueTrapWarningWhenROEFalls() throws {
        // 本淨比很低看起來便宜，但目前 ROE = 0.5 ÷ 25 = 2%，遠低於 5 年中位數 12%
        var d = detail(pbrStats: stats(0.8, 1.2, 1.6))
        d.roeStats = stats(8, 12, 15)
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 50, perToday: 25, pbrToday: 0.5, detail: d, referenceYear: 2026))
        XCTAssertEqual(valuation.label, .cheap)
        XCTAssertNotNil(valuation.warning)
        XCTAssertFalse(valuation.isReliable)
    }

    func testNoWarningWhenROEHolds() throws {
        var d = detail(pbrStats: stats(0.8, 1.2, 1.6))
        d.roeStats = stats(8, 12, 15)
        // ROE = 0.7 ÷ 6 ≈ 11.7%，接近中位數
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 50, perToday: 6, pbrToday: 0.7, detail: d, referenceYear: 2026))
        XCTAssertNil(valuation.warning)
        XCTAssertTrue(valuation.isReliable)
    }

    func testLossMakingCheapStockGetsWarning() throws {
        let d = detail(pbrStats: stats(0.8, 1.2, 1.6))
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 50, perToday: nil, pbrToday: 0.5, detail: d, referenceYear: 2026))
        XCTAssertNotNil(valuation.warning)
    }

    func testForwardDividendFromRevenueEPSAndPayout() throws {
        // 2025 全年 EPS 4（每季 1），2026 已配 3 元 → 配發率 75%
        // 近 4 季 EPS 4；近 3 個月營收比去年同期多 20% → 預估 EPS 4.8 → 預估股利 3.6
        let quarters = ["2025Q1", "2025Q2", "2025Q3", "2025Q4"].map { QuarterEPS(period: $0, eps: 1, revenue: 100) }
        let months = (1...12).map { MonthRevenue(month: String(format: "2025-%02d", $0), revenue: 10) }
            + (1...3).map { MonthRevenue(month: String(format: "2026-%02d", $0), revenue: 12) }
        let d = StockDetail(
            code: "2618", name: "測試", kind: .stock, updatedAt: "", quarterlyEPS: quarters,
            dividends: [DividendYear(year: 2026, cash: 3, stock: 0, payments: 1)], cashDividendTTM: 3,
            latestExDividendDate: nil, perStats: nil, pbrStats: nil, yieldStats: stats(4, 6, 8), monthly: [],
            monthlyRevenue: months
        )
        let forward = try XCTUnwrap(ValuationEngine.forwardDividend(detail: d, referenceYear: 2026))
        XCTAssertEqual(forward.revenueGrowth, 1.2, accuracy: 1e-9)
        XCTAssertEqual(forward.forwardEPS, 4.8, accuracy: 1e-9)
        XCTAssertEqual(forward.payout, 0.75, accuracy: 1e-9)
        XCTAssertEqual(forward.dividend, 3.6, accuracy: 1e-9)

        // 價位 = 3.6 ÷ 殖利率 8% / 6% / 4% = 45 / 60 / 90
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 55, pbrToday: nil, detail: d, referenceYear: 2026))
        let result = try XCTUnwrap(valuation.result(for: .forwardYield))
        XCTAssertEqual(result.band.cheap, 45, accuracy: 1e-9)
        XCTAssertEqual(result.band.fair, 60, accuracy: 1e-9)
        XCTAssertEqual(result.band.expensive, 90, accuracy: 1e-9)
    }

    func testForwardDividendNeedsLastYearRevenue() {
        let quarters = ["2025Q1", "2025Q2", "2025Q3", "2025Q4"].map { QuarterEPS(period: $0, eps: 1) }
        let d = StockDetail(
            code: "1", name: "x", kind: .stock, updatedAt: "", quarterlyEPS: quarters,
            dividends: [DividendYear(year: 2026, cash: 3, stock: 0, payments: 1)], cashDividendTTM: 3,
            latestExDividendDate: nil, perStats: nil, pbrStats: nil, monthly: [],
            monthlyRevenue: [MonthRevenue(month: "2026-01", revenue: 1), MonthRevenue(month: "2026-02", revenue: 1), MonthRevenue(month: "2026-03", revenue: 1)]
        )
        XCTAssertNil(ValuationEngine.forwardDividend(detail: d, referenceYear: 2026))
    }

    func testAnnualEPSNeedsFullYear() {
        let quarters = [
            QuarterEPS(period: "2024Q1", eps: 1), QuarterEPS(period: "2024Q2", eps: 1),
            QuarterEPS(period: "2024Q3", eps: 1), QuarterEPS(period: "2024Q4", eps: 1),
            QuarterEPS(period: "2025Q1", eps: 2),
        ]
        let d = StockDetail(
            code: "1", name: "x", kind: .stock, updatedAt: "", quarterlyEPS: quarters, dividends: [],
            cashDividendTTM: nil, latestExDividendDate: nil, perStats: nil, pbrStats: nil, monthly: []
        )
        XCTAssertEqual(d.annualEPS.count, 1)
        XCTAssertEqual(d.annualEPS.first?.eps, 4)
    }
}
