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
        XCTAssertTrue(valuation.allWarnings.isEmpty)
        XCTAssertEqual(valuation.confidence, .high)
    }

    func testValueTrapWarningWhenROEFalls() throws {
        // 本淨比很低看起來便宜，但目前 ROE = 0.5 ÷ 25 = 2%，遠低於 5 年中位數 12%
        var d = detail(pbrStats: stats(0.8, 1.2, 1.6))
        d.roeStats = stats(8, 12, 15)
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 50, perToday: 25, pbrToday: 0.5, detail: d, referenceYear: 2026))
        // 相對歷史便宜，但本益比 25 倍又沒有配息：不到「便宜」的絕對門檻，改標合理偏低。
        XCTAssertEqual(valuation.label, .fairLow)
        XCTAssertNotNil(valuation.labelNote)
        XCTAssertTrue(valuation.allWarnings.contains { $0.kind == .valueTrap })
        XCTAssertFalse(valuation.isReliable)
    }

    func testNoWarningWhenROEHolds() throws {
        var d = detail(pbrStats: stats(0.8, 1.2, 1.6))
        d.roeStats = stats(8, 12, 15)
        // ROE = 0.7 ÷ 6 ≈ 11.7%，接近中位數
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 50, perToday: 6, pbrToday: 0.7, detail: d, referenceYear: 2026))
        XCTAssertTrue(valuation.allWarnings.isEmpty)
        // 只能用本淨比法：信心低，不列入排行。
        XCTAssertEqual(valuation.confidence, .low)
        XCTAssertFalse(valuation.isReliable)
    }

    func testLossMakingCheapStockGetsWarning() throws {
        let d = detail(pbrStats: stats(0.8, 1.2, 1.6))
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 50, perToday: nil, pbrToday: 0.5, detail: d, referenceYear: 2026))
        XCTAssertTrue(valuation.allWarnings.contains { $0.kind == .loss })
    }

    /// 近 3 個月營收比去年同期多 `growth`（2025 每月 10，2026-01～03 每月 10 × growth）。
    private func months(growth: Double) -> [MonthRevenue] {
        (1...12).map { MonthRevenue(month: String(format: "2025-%02d", $0), revenue: 10) }
            + (1...3).map { MonthRevenue(month: String(format: "2026-%02d", $0), revenue: 10 * growth) }
    }

    func testForwardDividendFromRevenueEPSAndPayout() throws {
        // 近 4 季 EPS 4、最近一年股利 3 → 配發率 75%
        // 近 3 個月營收年增 20% → 預估 EPS 4.8 → 預估股利 3.6
        let forward = try XCTUnwrap(ValuationEngine.forwardDividend(trailingEPS: 4, latestDividend: 3, months: months(growth: 1.2)))
        XCTAssertEqual(forward.revenueGrowth, 1.2, accuracy: 1e-9)
        XCTAssertEqual(forward.forwardEPS, 4.8, accuracy: 1e-9)
        XCTAssertEqual(forward.payout, 0.75, accuracy: 1e-9)
        XCTAssertEqual(forward.dividend, 3.6, accuracy: 1e-9)
    }

    func testForwardGrowthIsCapped() throws {
        // 營收年增 56%：最多採計 30%
        let forward = try XCTUnwrap(ValuationEngine.forwardDividend(trailingEPS: 100, latestDividend: 20, months: months(growth: 1.56)))
        XCTAssertEqual(forward.revenueGrowth, 1.56, accuracy: 1e-9)
        XCTAssertEqual(forward.appliedGrowth, 1.3, accuracy: 1e-9)
        XCTAssertEqual(forward.forwardEPS, 130, accuracy: 1e-9)
        // 配發率用最近一年（20 ÷ 100），預估股利 26
        XCTAssertEqual(forward.dividend, 26, accuracy: 1e-9)
    }

    func testForwardYieldMethodUsesForwardYieldHistory() throws {
        // 收盤 55、今日本益比 13.75 → 近 4 季 EPS 4；最近一年股利 3；營收年增 20% → 預估股利 3.6
        // 隔年殖利率 8% / 6% / 4% → 45 / 60 / 90；一般殖利率不用在這個方法。
        var d = detail(dividends: paid(2021...2025, cash: 3), cashTTM: 3, yieldStats: stats(5, 7, 9))
        d.forwardYieldStats = stats(4, 6, 8)
        d.monthlyRevenue = months(growth: 1.2)
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 55, perToday: 13.75, pbrToday: nil, dividendPerShareToday: 3, detail: d, referenceYear: 2026
        ))
        let result = try XCTUnwrap(valuation.result(for: .forwardYield))
        XCTAssertEqual(result.basis, 3.6, accuracy: 1e-9)
        XCTAssertEqual(result.band.cheap, 45, accuracy: 1e-9)
        XCTAssertEqual(result.band.fair, 60, accuracy: 1e-9)
        XCTAssertEqual(result.band.expensive, 90, accuracy: 1e-9)
    }

    func testDividendAndForwardYieldCountAsOneVote() throws {
        // 本益比法 100、股利法 160、預估殖利率法 180、本淨比法 80
        // → 股利類合併成 170 一票 → 中位數（80、100、170）= 100，不是四個數的中位數 130。
        let band = { (fair: Double) in ValuationBand(cheap: fair * 0.8, fair: fair, expensive: fair * 1.2) }
        let results = [
            MethodResult(method: .per, basis: 1, multiples: band(1), band: band(100)),
            MethodResult(method: .dividend, basis: 1, multiples: band(1), band: band(160)),
            MethodResult(method: .forwardYield, basis: 1, multiples: band(1), band: band(180)),
            MethodResult(method: .pbr, basis: 1, multiples: band(1), band: band(80)),
        ]
        let votes = ValuationEngine.compositeVotes(results)
        XCTAssertEqual(votes.map(\.fair), [100, 170, 80])
        XCTAssertEqual(ValuationEngine.compositeVotes(Array(results.prefix(2))).count, 2)
    }

    func testForwardYieldSkipsTinyEPS() throws {
        // 本益比 500：EPS 幾乎是 0，配發率被壓到 100%、預估股利趨近 0，不計算。
        var d = detail(dividends: paid(2021...2025, cash: 1), cashTTM: 1, yieldStats: stats(5, 7, 9))
        d.forwardYieldStats = stats(4, 6, 8)
        d.monthlyRevenue = months(growth: 1)
        let valuation = ValuationEngine.evaluate(
            kind: .stock, close: 20, perToday: 500, pbrToday: nil, dividendPerShareToday: 1, detail: d, referenceYear: 2026
        )
        XCTAssertNil(valuation?.result(for: .forwardYield))
    }

    func testForwardYieldSkipsFinancials() throws {
        var d = detail(dividends: paid(2021...2025, cash: 3), cashTTM: 3, yieldStats: stats(5, 7, 9))
        d.forwardYieldStats = stats(4, 6, 8)
        d.monthlyRevenue = months(growth: 1.2)
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 55, perToday: 13.75, pbrToday: nil, dividendPerShareToday: 3, detail: d,
            referenceYear: 2026, industry: "金融保險業"
        ))
        XCTAssertNil(valuation.result(for: .forwardYield))
    }

    func testRevenueGrowthNeedsThreeMonthsAndLastYear() {
        XCTAssertEqual(ValuationEngine.revenueGrowth(months(growth: 0.8)) ?? 0, 0.8, accuracy: 1e-9)
        // 沒有去年同期
        let noLastYear = [MonthRevenue(month: "2026-01", revenue: 1), MonthRevenue(month: "2026-02", revenue: 1), MonthRevenue(month: "2026-03", revenue: 1)]
        XCTAssertNil(ValuationEngine.revenueGrowth(noLastYear))
        // 最新月份往前少一個月
        let gap = months(growth: 1).filter { $0.month != "2026-02" }
        XCTAssertNil(ValuationEngine.revenueGrowth(gap))
    }

    func testShiftMonth() {
        XCTAssertEqual(ValuationEngine.shiftMonth("2026-03", by: -3), "2025-12")
        XCTAssertEqual(ValuationEngine.shiftMonth("2026-10", by: -12), "2025-10")
        XCTAssertEqual(ValuationEngine.shiftMonth("2025-12", by: 1), "2026-01")
    }

    // MARK: 本淨比法的 ROE 調整

    private func monthlyROE(per: Double, pbr: Double) -> [MonthlyRatio] {
        (1...12).map { MonthlyRatio(month: String(format: "2026-%02d", $0), per: per, pbr: pbr) }
    }

    func testPBRMultiplesShrinkWhenROEFalls() throws {
        // 5 年 ROE 中位數 10%，近一年 ROE = 1.4 ÷ 20 = 7% → 本淨比倍數 × 0.7
        var d = detail(pbrStats: stats(1, 1.5, 2))
        d.roeStats = stats(8, 10, 12)
        d.monthly = monthlyROE(per: 20, pbr: 1.4)
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 100, perToday: 20, pbrToday: 1.25, detail: d, referenceYear: 2026))
        let pbr = try XCTUnwrap(valuation.result(for: .pbr))
        XCTAssertEqual(pbr.multiples.fair, 1.05, accuracy: 1e-9)
        XCTAssertEqual(pbr.band.fair, 84, accuracy: 1e-9)   // 淨值 80 × 1.05
        XCTAssertNotNil(pbr.note)
    }

    func testCyclicalIndustryPBRIsNotAdjusted() throws {
        var d = detail(pbrStats: stats(1, 1.5, 2))
        d.roeStats = stats(8, 10, 12)
        d.monthly = monthlyROE(per: 20, pbr: 1.4)
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 100, perToday: 20, pbrToday: 1.25, detail: d, referenceYear: 2026, industry: "航運業"
        ))
        XCTAssertEqual(try XCTUnwrap(valuation.result(for: .pbr)).multiples.fair, 1.5, accuracy: 1e-9)
    }

    func testPBRAdjustmentHasFloorAndNoBonus() throws {
        var d = detail(pbrStats: stats(1, 1.5, 2))
        d.roeStats = stats(8, 10, 12)
        // 近一年虧損（沒有本益比）→ ROE 0 → 最多打 5 折
        d.monthly = (1...12).map { MonthlyRatio(month: String(format: "2026-%02d", $0), per: nil, pbr: 1) }
        XCTAssertEqual(ValuationEngine.roeAdjustment(detail: d)?.factor ?? 0, 0.5, accuracy: 1e-9)
        // ROE 20% 高於中位數 → 不加分
        d.monthly = monthlyROE(per: 10, pbr: 2)
        XCTAssertEqual(ValuationEngine.roeAdjustment(detail: d)?.factor ?? 0, 1, accuracy: 1e-9)
    }

    // MARK: 警示與信心

    private func quarters(_ eps: [Double]) -> [QuarterEPS] {
        eps.enumerated().map { QuarterEPS(period: "2026Q\($0.offset + 1)", eps: $0.element) }
    }

    /// 本益比法與股利法都便宜的股票（本益比 10、殖利率 5%）。
    private func cheapStock() -> StockDetail {
        detail(dividends: paid(2021...2025, cash: 4), cashTTM: 4, perStats: stats(12, 14, 16), yieldStats: stats(3, 3.5, 4))
    }

    func testCheapStockWithoutIssuesIsReliable() throws {
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 80, perToday: 10, pbrToday: nil, dividendPerShareToday: 4, detail: cheapStock(), referenceYear: 2026
        ))
        XCTAssertEqual(valuation.label, .cheap)
        XCTAssertTrue(valuation.allWarnings.isEmpty)
        XCTAssertEqual(valuation.confidence, .high)
        XCTAssertTrue(valuation.isReliable)
    }

    func testOneOffEarningsWarning() throws {
        var d = cheapStock()
        d.quarterlyEPS = quarters([0.3, 0.3, 0.4, 7])
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 80, perToday: 10, pbrToday: nil, dividendPerShareToday: 4, detail: d, referenceYear: 2026
        ))
        XCTAssertEqual(valuation.allWarnings.map(\.kind), [.oneOffEarnings])
        XCTAssertFalse(valuation.isReliable)
    }

    func testRecentLossWarning() throws {
        var d = cheapStock()
        d.quarterlyEPS = quarters([5, 5, -0.5, -1.5])
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 80, perToday: 10, pbrToday: nil, dividendPerShareToday: 4, detail: d, referenceYear: 2026
        ))
        XCTAssertTrue(valuation.allWarnings.contains { $0.kind == .recentLoss })
    }

    func testRevenueDeclineWarning() throws {
        var d = cheapStock()
        d.monthlyRevenue = months(growth: 0.7)
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 80, perToday: 10, pbrToday: nil, dividendPerShareToday: 4, detail: d, referenceYear: 2026
        ))
        XCTAssertEqual(valuation.allWarnings.map(\.kind), [.revenueDecline])
    }

    func testExtremeDiscountNeedsReview() throws {
        // 合理價約 112，現價 50 → 低 55%
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 50, perToday: 6.25, pbrToday: nil, dividendPerShareToday: 4, detail: cheapStock(), referenceYear: 2026
        ))
        XCTAssertTrue(valuation.allWarnings.contains { $0.kind == .needsReview })
        XCTAssertFalse(valuation.isReliable)
    }

    func testExpensiveStockHasNoWarnings() throws {
        var d = cheapStock()
        d.quarterlyEPS = quarters([0.3, 0.3, 0.4, 7])
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 150, perToday: 20, pbrToday: nil, dividendPerShareToday: 4, detail: d, referenceYear: 2026
        ))
        XCTAssertEqual(valuation.label, .expensive)
        XCTAssertTrue(valuation.allWarnings.isEmpty)
    }

    func testShortHistoryIsLowConfidence() throws {
        let d = detail(dividends: paid(2021...2025, cash: 4), cashTTM: 4, perStats: stats(12, 14, 16, count: 100), yieldStats: stats(3, 3.5, 4, count: 100))
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 80, perToday: 10, pbrToday: nil, dividendPerShareToday: 4, detail: d, referenceYear: 2026
        ))
        XCTAssertEqual(valuation.confidence, .low)
        XCTAssertFalse(valuation.isReliable)
    }

    func testDividendOnlyETFIsMediumConfidence() throws {
        let d = detail(kind: .etf, dividends: paid(2021...2025, cash: 2), cashTTM: 2, yieldStats: stats(2.5, 4, 5))
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .etf, close: 45, pbrToday: nil, detail: d, referenceYear: 2026))
        XCTAssertEqual(valuation.confidence, .medium)
        XCTAssertTrue(valuation.isReliable)
    }

    // MARK: 獲利變化、絕對門檻、排序分數

    func testEarningsJumpSkipsPERMethod() throws {
        // 近 4 季 EPS 8，一年前只有 2 → 歷史本益比不可比，本益比法不採用。
        var d = cheapStock()
        d.epsYearAgo = 2
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 80, perToday: 10, pbrToday: nil, dividendPerShareToday: 4, detail: d, referenceYear: 2026
        ))
        XCTAssertNil(valuation.result(for: .per))
        XCTAssertTrue(valuation.allWarnings.contains { $0.kind == .earningsJump })
    }

    func testTurnaroundFromLossCountsAsJump() throws {
        var d = cheapStock()
        d.epsYearAgo = 0
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 80, perToday: 10, pbrToday: nil, dividendPerShareToday: 4, detail: d, referenceYear: 2026
        ))
        XCTAssertNil(valuation.result(for: .per))
    }

    func testEarningsDropCutsDividendBasis() throws {
        // 近 4 季 EPS 8，一年前 16 → 少一半：股利 4 下修成 2，並加上警示。
        var d = cheapStock()
        d.epsYearAgo = 16
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(
            kind: .stock, close: 80, perToday: 10, pbrToday: nil, dividendPerShareToday: 4, detail: d, referenceYear: 2026
        ))
        XCTAssertEqual(try XCTUnwrap(valuation.result(for: .dividend)).basis, 2, accuracy: 1e-9)
        XCTAssertTrue(valuation.allWarnings.contains { $0.kind == .earningsDrop })
    }

    func testCheapNeedsAbsoluteAnchor() {
        let band = ValuationBand(cheap: 100, fair: 120, expensive: 150)
        let relative = ValuationEngine.label(close: 90, band: band)
        XCTAssertEqual(relative, .cheap)
        // 本益比 30 倍、殖利率 2% → 合理偏低
        XCTAssertEqual(ValuationEngine.anchoredLabel(relative, kind: .stock, per: 30, dividendYield: 2).label, .fairLow)
        // 本益比 15 倍或殖利率 5% 任一符合 → 維持便宜
        XCTAssertEqual(ValuationEngine.anchoredLabel(relative, kind: .stock, per: 15, dividendYield: 1).label, .cheap)
        XCTAssertEqual(ValuationEngine.anchoredLabel(relative, kind: .stock, per: 30, dividendYield: 5).label, .cheap)
        // ETF 不套用
        XCTAssertEqual(ValuationEngine.anchoredLabel(relative, kind: .etf, per: nil, dividendYield: nil).label, .cheap)
    }

    func testValueScoreCapsDiscount() {
        let band = ValuationBand(cheap: 80, fair: 100, expensive: 130)
        func summary(discount: Double, confidence: ValuationConfidence) -> StockSummary {
            StockSummary(
                code: "1", name: "x", market: .twse, kind: .stock, industry: nil, close: 100 * (1 - discount), change: 0, volume: 1,
                per: 10, pbr: 1, dividendYield: 5, epsTTM: nil, consecutiveDividendYears: nil,
                valuation: Valuation(methods: [], band: band, label: .cheap, discount: discount, confidence: confidence),
                detailUpdatedAt: nil
            )
        }
        // 折價 60% 只算 35%：0.35 + 1/10 + 5%
        XCTAssertEqual(summary(discount: 0.6, confidence: .high).valueScore ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(summary(discount: 0.2, confidence: .high).valueScore ?? 0, 0.35, accuracy: 1e-9)
        XCTAssertNil(summary(discount: 0.2, confidence: .medium).valueScore)
    }

    func testBondAndLeveragedETFsAreNotValued() {
        for code in ["00679B", "00631L", "00632R", "00635U", "00687C", "00980D"] {
            var d = detail(kind: .etf, dividends: paid(2021...2025, cash: 2), cashTTM: 2, yieldStats: stats(2.5, 4, 5))
            d.code = code
            XCTAssertNil(ValuationEngine.evaluate(kind: .etf, close: 45, pbrToday: nil, detail: d, referenceYear: 2026), code)
        }
        XCTAssertTrue(ValuationEngine.isValuedETF(code: "0056"))
        XCTAssertTrue(ValuationEngine.isValuedETF(code: "00400A"))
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
