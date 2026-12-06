import XCTest
@testable import LowtideCore

final class ValuationEngineTests: XCTestCase {
    private func detail(
        kind: SecurityKind = .stock,
        eps: [Double] = [],
        dividends: [DividendYear] = [],
        perStats: RatioStats? = nil,
        pbrStats: RatioStats? = nil
    ) -> StockDetail {
        StockDetail(
            code: "1234", name: "測試", kind: kind, updatedAt: "2026-12-01",
            quarterlyEPS: eps.enumerated().map { QuarterEPS(period: "2025Q\($0.offset % 4 + 1)", eps: $0.element) },
            dividends: dividends, cashDividendTTM: nil, latestExDividendDate: nil,
            perStats: perStats, pbrStats: pbrStats, monthly: []
        )
    }

    private func stats(_ p25: Double, _ p50: Double, _ p75: Double, count: Int = 1000) -> RatioStats {
        RatioStats(p25: p25, p50: p50, p75: p75, min: p25 / 2, max: p75 * 2, count: count, from: "2021-12-01", to: "2026-12-01")
    }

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

    func testStockDividendAllowsOneMissingYear() {
        let paid = [2021, 2022, 2023, 2025].map { DividendYear(year: $0, cash: 2, stock: 0, payments: 1) }
        let basis = ValuationEngine.dividendBasis(dividends: paid, kind: .stock, referenceYear: 2026, years: 5)
        XCTAssertEqual(basis?.average, 8.0 / 5)
        XCTAssertNil(basis?.note)
    }

    func testStockDividendSkipsTwoMissingYears() {
        let paid = [2021, 2023, 2025].map { DividendYear(year: $0, cash: 2, stock: 0, payments: 1) }
        XCTAssertNil(ValuationEngine.dividendBasis(dividends: paid, kind: .stock, referenceYear: 2026, years: 5))
    }

    func testYoungETFUsesActualYears() {
        let paid = [2024, 2025].map { DividendYear(year: $0, cash: 3, stock: 0, payments: 4) }
        let basis = ValuationEngine.dividendBasis(dividends: paid, kind: .etf, referenceYear: 2026, years: 5)
        XCTAssertEqual(basis?.average, 3)
        XCTAssertEqual(basis?.yearsUsed, 2)
        XCTAssertNotNil(basis?.note)
    }

    func testCurrentYearDividendIsIgnored() {
        let paid = [DividendYear(year: 2026, cash: 5, stock: 0, payments: 1)]
        XCTAssertNil(ValuationEngine.dividendBasis(dividends: paid, kind: .etf, referenceYear: 2026, years: 5))
    }

    func testConsecutiveDividendYears() {
        let paid = [2019, 2021, 2022, 2023, 2024, 2025].map { DividendYear(year: $0, cash: 1, stock: 0, payments: 1) }
        XCTAssertEqual(ValuationEngine.consecutiveDividendYears(paid, referenceYear: 2026), 5)
    }

    func testCompositeIsMedianOfThreeMethods() throws {
        let dividends = (2021...2025).map { DividendYear(year: $0, cash: 5, stock: 0, payments: 1) }
        let d = detail(
            eps: [2.5, 2.5, 2.5, 2.5],                 // TTM 10
            dividends: dividends,                       // 平均 5 → 80 / 100 / 160
            perStats: stats(10, 12, 15),                // 100 / 120 / 150
            pbrStats: stats(1, 1.5, 2)                  // 淨值 100 / 1.25 = 80 → 80 / 120 / 160
        )
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .stock, close: 100, pbrToday: 1.25, detail: d, referenceYear: 2026))
        XCTAssertEqual(valuation.methods.map(\.method), [.per, .dividend, .pbr])
        XCTAssertEqual(valuation.band.cheap, 80, accuracy: 1e-9)
        XCTAssertEqual(valuation.band.fair, 120, accuracy: 1e-9)
        XCTAssertEqual(valuation.band.expensive, 160, accuracy: 1e-9)
        XCTAssertEqual(valuation.label, .fairLow)
        XCTAssertEqual(valuation.discount, 20.0 / 120, accuracy: 1e-9)
    }

    func testETFUsesDividendOnly() throws {
        let dividends = (2021...2025).map { DividendYear(year: $0, cash: 2, stock: 0, payments: 4) }
        let d = detail(kind: .etf, eps: [1, 1, 1, 1], dividends: dividends, perStats: stats(10, 12, 15))
        let valuation = try XCTUnwrap(ValuationEngine.evaluate(kind: .etf, close: 30, pbrToday: nil, detail: d, referenceYear: 2026))
        XCTAssertEqual(valuation.methods.map(\.method), [.dividend])
        XCTAssertEqual(valuation.band.fair, 40, accuracy: 1e-9)
        XCTAssertEqual(valuation.label, .cheap)
    }

    func testLossMakingStockSkipsPER() {
        let d = detail(eps: [-1, -1, 0.5, 0.2], perStats: stats(10, 12, 15))
        XCTAssertNil(ValuationEngine.evaluate(kind: .stock, close: 50, pbrToday: nil, detail: d, referenceYear: 2026))
    }

    func testTooLittleHistorySkipsRatioMethods() {
        let d = detail(eps: [1, 1, 1, 1], perStats: stats(10, 12, 15, count: 30))
        XCTAssertNil(ValuationEngine.evaluate(kind: .stock, close: 50, pbrToday: nil, detail: d, referenceYear: 2026))
    }

    func testLabels() {
        let band = ValuationBand(cheap: 80, fair: 100, expensive: 130)
        XCTAssertEqual(ValuationEngine.label(close: 80, band: band), .cheap)
        XCTAssertEqual(ValuationEngine.label(close: 95, band: band), .fairLow)
        XCTAssertEqual(ValuationEngine.label(close: 120, band: band), .fairHigh)
        XCTAssertEqual(ValuationEngine.label(close: 131, band: band), .expensive)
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
