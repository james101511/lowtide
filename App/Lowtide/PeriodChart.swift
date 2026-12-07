import SwiftUI
import Charts
import LowtideCore

/// 圖表的期間：月、季、年。
enum ChartPeriod: String, CaseIterable, Identifiable {
    case month = "月", quarter = "季", year = "年"
    var id: String { rawValue }
}

/// 圖表上的一根柱子：一個月、一季或一年。
struct PeriodBar: Identifiable, Equatable {
    var id: String { key }
    /// 排序與 X 軸用的鍵：2026-10、2026Q3、2026
    var key: String
    /// X 軸標籤
    var label: String
    var value: Double
    /// 去年同期（同樣的月份或季別合計）
    var lastYear: Double?
    /// 今年還沒結束的年度
    var partial = false

    var growth: Double? {
        guard let lastYear, lastYear > 0 else { return nil }
        return value / lastYear - 1
    }
}

/// 圖表下方的一格數字。
struct PeriodStat {
    var title: String
    var text: String
    var color: Color? = nil

    static func growth(_ title: String, _ value: Double?) -> PeriodStat {
        guard let value else { return PeriodStat(title: title, text: "—") }
        return PeriodStat(title: title, text: "\(value >= 0 ? "+" : "")\(Format.percent(value))", color: Theme.change(value))
    }
}

/// 把月營收、季 EPS 合併成月、季、年的柱子。
/// 季、年只取資料齊全的期間；今年另外加一根「累計到最新」的柱子，去年同期也取同樣的月份或季別。
enum PeriodBars {
    static func monthKey(_ year: Int, _ month: Int) -> String {
        "\(year)-\(month < 10 ? "0" : "")\(month)"
    }

    static func revenue(_ months: [MonthRevenue], period: ChartPeriod) -> [PeriodBar] {
        let byMonth = Dictionary(months.map { ($0.month, $0.revenue) }, uniquingKeysWith: { _, last in last })
        func sum(_ keys: [String]) -> Double? {
            let values = keys.compactMap { byMonth[$0] }
            return values.count == keys.count ? values.reduce(0, +) : nil
        }
        guard let latest = months.map(\.month).max(), let first = months.map(\.month).min(),
              let latestYear = Int(latest.prefix(4)), let latestMonth = Int(latest.suffix(2)),
              let firstYear = Int(first.prefix(4)) else { return [] }

        switch period {
        case .month:
            return months.suffix(12).map { item in
                PeriodBar(
                    key: item.month, label: "\(Int(item.month.suffix(2)) ?? 0)", value: item.revenue,
                    lastYear: byMonth[ValuationEngine.shiftMonth(item.month, by: -12)]
                )
            }
        case .quarter:
            var bars: [PeriodBar] = []
            for year in firstYear...latestYear {
                for quarter in 1...4 {
                    let keys = (1...3).map { monthKey(year, (quarter - 1) * 3 + $0) }
                    guard let value = sum(keys) else { continue }
                    bars.append(PeriodBar(
                        key: "\(year)Q\(quarter)", label: "\(year % 100)Q\(quarter)", value: value,
                        lastYear: sum(keys.map { ValuationEngine.shiftMonth($0, by: -12) })
                    ))
                }
            }
            return Array(bars.suffix(8))
        case .year:
            var bars: [PeriodBar] = []
            for year in firstYear...latestYear {
                let last = year == latestYear ? latestMonth : 12
                let keys = (1...last).map { monthKey(year, $0) }
                guard let value = sum(keys) else { continue }
                bars.append(PeriodBar(
                    key: "\(year)", label: last < 12 ? "\(year) 1–\(last)月" : "\(year)", value: value,
                    lastYear: sum(keys.map { ValuationEngine.shiftMonth($0, by: -12) }), partial: last < 12
                ))
            }
            return Array(bars.suffix(4))
        }
    }

    static func eps(_ quarters: [QuarterEPS], period: ChartPeriod) -> [PeriodBar] {
        let byPeriod = Dictionary(quarters.map { ($0.period, $0.eps) }, uniquingKeysWith: { _, last in last })
        func key(_ year: Int, _ quarter: Int) -> String { "\(year)Q\(quarter)" }
        func sum(_ keys: [String]) -> Double? {
            let values = keys.compactMap { byPeriod[$0] }
            return values.count == keys.count ? values.reduce(0, +) : nil
        }
        let years = quarters.compactMap(\.year)
        guard let firstYear = years.min(), let latestYear = years.max() else { return [] }

        switch period {
        case .month, .quarter:
            return quarters.suffix(8).compactMap { quarter in
                guard let year = quarter.year, let q = Int(quarter.period.suffix(1)) else { return nil }
                return PeriodBar(
                    key: quarter.period, label: "\(year % 100)Q\(q)", value: quarter.eps,
                    lastYear: byPeriod[key(year - 1, q)]
                )
            }
        case .year:
            var bars: [PeriodBar] = []
            for year in firstYear...latestYear {
                let reported = (1...4).filter { byPeriod[key(year, $0)] != nil }
                let last = year == latestYear ? (reported.max() ?? 0) : 4
                guard last > 0 else { continue }
                let keys = (1...last).map { key(year, $0) }
                guard let value = sum(keys) else { continue }
                bars.append(PeriodBar(
                    key: "\(year)", label: last < 4 ? "\(year) Q1–Q\(last)" : "\(year)", value: value,
                    lastYear: sum((1...last).map { key(year - 1, $0) }), partial: last < 4
                ))
            }
            return Array(bars.suffix(5))
        }
    }
}

/// 可切換期間的柱狀圖卡片（每股盈餘、營收共用）。
///
/// 切換時版面不跳動：統計列固定 3 格、圖例固定一行、Y 軸標籤固定寬度，圖表用淡入淡出換。
struct PeriodChartCard: View {
    var title: String
    var options: [ChartPeriod]
    @Binding var period: ChartPeriod
    var bars: [PeriodBar]
    /// 柱子上要不要標數字
    var showValues: Bool
    var format: (Double) -> String
    var barLegend: String
    var lastYearLegend: String
    var unit: String
    var stats: [PeriodStat]
    var emptyText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                Picker("期間", selection: $period.animation(.easeInOut(duration: 0.2))) {
                    ForEach(options) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: CGFloat(options.count) * 50)
            }
            if bars.isEmpty {
                Text(emptyText).foregroundStyle(.secondary)
            } else {
                chart
                    .id(period)
                    .transition(.opacity)
                legend
                Divider()
                HStack(alignment: .top, spacing: 10) {
                    ForEach(Array(stats.prefix(3).enumerated()), id: \.offset) { _, stat in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(stat.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(stat.text)
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(stat.color ?? .primary)
                                .lineLimit(1)
                                .contentTransition(.numericText())
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .card(padding: 18)
    }

    private var chart: some View {
        Chart {
            ForEach(bars) { bar in
                BarMark(x: .value("期間", bar.key), y: .value("數值", bar.value))
                    .cornerRadius(4)
                    .foregroundStyle((bar.value >= 0 ? Theme.accent : Theme.down).opacity(bar.partial ? 0.5 : 1).gradient)
                    .annotation(position: bar.value >= 0 ? .top : .bottom, spacing: 3) {
                        if showValues {
                            Text(format(bar.value))
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
            }
            ForEach(bars.filter { $0.lastYear != nil }) { bar in
                LineMark(x: .value("期間", bar.key), y: .value("去年同期", bar.lastYear ?? 0))
                    .foregroundStyle(Color.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .interpolationMethod(.monotone)
                PointMark(x: .value("期間", bar.key), y: .value("去年同期", bar.lastYear ?? 0))
                    .foregroundStyle(Color.secondary)
                    .symbolSize(14)
            }
        }
        .chartXAxis {
            AxisMarks(values: bars.map(\.key)) { value in
                AxisValueLabel {
                    if let key = value.as(String.self) {
                        Text(bars.first { $0.key == key }?.label ?? key)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3]))
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        // 固定寬度：切換期間時數字位數不同，圖表才不會左右跳。
                        Text(number.formatted(.number.precision(.fractionLength(0...1))))
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
        }
        .frame(height: 190)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            legendItem(Theme.accent, barLegend)
            legendItem(.secondary, lastYearLegend, dashed: true)
            if let partial = bars.last(where: \.partial) {
                legendItem(Theme.accent.opacity(0.5), "淺色：\(partial.label)")
            }
            Spacer(minLength: 0)
            Text(unit)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .frame(height: 16)
    }

    private func legendItem(_ color: Color, _ text: String, dashed: Bool = false) -> some View {
        HStack(spacing: 5) {
            if dashed {
                Rectangle().fill(color).frame(width: 12, height: 1.5)
            } else {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            }
            Text(text)
        }
    }
}
