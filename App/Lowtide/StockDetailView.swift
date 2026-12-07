import SwiftUI
import Charts
import LowtideCore

struct StockDetailView: View {
    let code: String

    @Environment(MarketStore.self) private var store
    @Environment(Watchlist.self) private var watchlist
    @State private var detail: StockDetail?
    @State private var loadError: String?
    @AppStorage("revenuePeriod") private var revenuePeriod: RevenuePeriod = .month

    var body: some View {
        ScrollView {
            if let stock = store.stock(code) {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    hero(stock)
                    valuationCard(stock)
                    metrics(stock)
                    if let detail {
                        if stock.kind == .stock {
                            epsCard(detail)
                            revenueCard(detail)
                        }
                        dividendCard(stock, detail)
                        methodsCard(stock, detail)
                    } else if let loadError {
                        Label(loadError, systemImage: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .card()
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding()
                    }
                    DataDateFooter(date: store.snapshot?.date)
                }
                .padding(Theme.pagePadding)
                .page()
            } else {
                ContentUnavailableView("找不到 \(code)", systemImage: "questionmark.circle")
                    .padding(.top, 80)
            }
        }
        .background(Theme.background)
        .navigationTitle(store.stock(code)?.name ?? code)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem {
                Button {
                    withAnimation { watchlist.toggle(code) }
                } label: {
                    Label(watchlist.contains(code) ? "移出自選" : "加入自選",
                          systemImage: watchlist.contains(code) ? "star.fill" : "star")
                }
                .tint(watchlist.contains(code) ? .yellow : Theme.accent)
            }
        }
        // 正在看的這檔：盤中每 15 秒更新即時價。
        .task(id: code) {
            while !Task.isCancelled {
                await store.refreshLive([code])
                try? await Task.sleep(for: .seconds(MarketHours.isOpen ? 15 : 600))
            }
        }
        .task(id: code) {
            watchlist.recordVisit(code)
            do {
                detail = try await store.detail(for: code)
                loadError = nil
            } catch {
                loadError = store.stock(code)?.detailUpdatedAt == nil
                    ? "這檔的明細還沒回補，每日批次會陸續補上。"
                    : "明細下載失敗：\(error.localizedDescription)"
            }
        }
    }

    // MARK: 標頭

    private func hero(_ stock: StockSummary) -> some View {
        HStack(alignment: .top, spacing: 14) {
            StockAvatar(stock: stock, size: 52)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(stock.name).font(.title2.weight(.bold))
                    if stock.kind == .etf { KindBadge(kind: .etf) }
                }
                Text([stock.code, stock.market.title, stock.industry].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(Format.price(stock.close))
                        .font(.system(size: 38, weight: .bold, design: .rounded).monospacedDigit())
                    ChangePill(change: stock.change, close: stock.close)
                }
                .padding(.top, 4)
                if let caption = store.priceCaption(stock.code) {
                    Label(caption, systemImage: caption.hasPrefix("即時") ? "dot.radiowaves.left.and.right" : "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: 估值

    private func valuationCard(_ stock: StockSummary) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("合理價").font(.headline)
                Spacer()
                LabelBadge(label: stock.valuation?.label)
            }
            if let valuation = stock.valuation, !valuation.isConclusive {
                Text("各方法算出的合理價相差 \(Format.number(valuation.spread, digits: 1)) 倍，這檔不適合用單一價位判斷貴或便宜。請看下方各方法的價位。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let valuation = stock.valuation {
                ValuationGauge(band: valuation.band, price: stock.close)
                HStack(spacing: 8) {
                    Image(systemName: valuation.discount >= 0 ? "arrow.down.right" : "arrow.up.right")
                    Text(valuation.discount >= 0
                         ? "現價比合理價低 \(Format.percent(valuation.discount))"
                         : "現價比合理價高 \(Format.percent(-valuation.discount))")
                    Spacer()
                    Text(confidenceText(valuation))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .foregroundStyle(valuation.label.color)
                if !valuation.allWarnings.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(valuation.allWarnings, id: \.self) { warning in
                            Label {
                                Text("\(Text(warning.kind.title).bold())：\(warning.message)")
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill")
                            }
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                if let note = valuation.labelNote {
                    Label(note, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let note = valuation.confidenceNote {
                    Label(note, systemImage: "gauge.with.dots.needle.33percent")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if stock.kind == .etf, let benchmark = detail?.benchmark {
                    Text("大盤型 ETF 只用本益比法，以\(benchmark)的市值加權本益比估算。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(noValuationText(stock))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .card(padding: 18)
    }

    private func confidenceText(_ valuation: Valuation) -> String {
        let methods = "\(valuation.methods.count) 種方法"
        guard let confidence = valuation.confidence else { return methods }
        return "\(methods) · 信心\(confidence.title)"
    }

    private func noValuationText(_ stock: StockSummary) -> String {
        if stock.kind == .etf, !ValuationEngine.isValuedETF(code: stock.code) {
            return "債券、槓桿、反向、期貨與平衡型 ETF 的價格由利率、期貨或槓桿決定，不估值。"
        }
        return stock.detailUpdatedAt == nil
            ? "明細尚未回補，暫時無法估值。"
            : "資料不足，無法估值（例如虧損、配息不穩定或上市時間太短）。"
    }

    private func metrics(_ stock: StockSummary) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
            MetricTile(title: stock.kind == .etf ? "加權本益比" : "本益比", value: Format.number(stock.per), symbol: "chart.bar")
            MetricTile(title: stock.kind == .etf ? "加權本淨比" : "本淨比", value: Format.number(stock.pbr), symbol: "building.columns")
            MetricTile(title: "殖利率", value: Format.percentNumber(stock.dividendYield), symbol: "percent")
            if stock.kind == .etf {
                MetricTile(title: "近一年配息", value: Format.number(detail?.cashDividendTTM), symbol: "dollarsign.circle")
            } else {
                MetricTile(title: "近 4 季 EPS", value: Format.number(stock.epsTTM), symbol: "dollarsign.circle")
            }
            MetricTile(title: "連續配息", value: stock.consecutiveDividendYears.map { "\($0) 年" } ?? "—", symbol: "calendar")
            MetricTile(title: "成交量", value: "\(Format.lots(stock.volume)) 張", symbol: "arrow.left.arrow.right")
        }
    }

    // MARK: EPS

    private func epsCard(_ detail: StockDetail) -> some View {
        let quarters = Array(detail.quarterlyEPS.suffix(8))
        let annual = Array(detail.annualEPS.suffix(4))
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("每股盈餘").font(.headline)
                Spacer()
                Text("單季 · 元").font(.caption).foregroundStyle(.secondary)
            }
            if quarters.isEmpty {
                Text("沒有 EPS 資料").foregroundStyle(.secondary)
            } else {
                Chart(quarters, id: \.period) { quarter in
                    BarMark(x: .value("季", shortQuarter(quarter.period)), y: .value("EPS", quarter.eps), width: .fixed(26))
                        .cornerRadius(6)
                        .foregroundStyle(quarter.eps >= 0 ? Theme.accent.gradient : Theme.down.gradient)
                        .annotation(position: quarter.eps >= 0 ? .top : .bottom, spacing: 4) {
                            Text(Format.number(quarter.eps))
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3]))
                        AxisValueLabel()
                    }
                }
                .chartXAxis {
                    AxisMarks { _ in AxisValueLabel() }
                }
                .frame(height: 190)
            }
            if !annual.isEmpty {
                Divider()
                HStack(spacing: 10) {
                    ForEach(Array(annual.enumerated()), id: \.offset) { index, item in
                        let previous = index > 0 ? annual[index - 1].eps : nil
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(String(item.year)) 全年").font(.caption).foregroundStyle(.secondary)
                            Text(Format.number(item.eps)).font(.headline.monospacedDigit())
                            if let previous, previous > 0 {
                                let growth = (item.eps - previous) / previous
                                Text("\(growth >= 0 ? "+" : "")\(Format.percent(growth))")
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundStyle(Theme.change(growth))
                            } else {
                                Text(" ").font(.caption)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .card(padding: 18)
    }

    private func shortQuarter(_ period: String) -> String {
        // "2026Q3" → "26Q3"
        String(period.dropFirst(2))
    }

    // MARK: 月營收

    private enum RevenuePeriod: String, CaseIterable, Identifiable {
        case month = "月", quarter = "季", year = "年"
        var id: String { rawValue }
    }

    private struct RevenueBar: Identifiable {
        var id: String { key }
        /// 排序用的鍵：2026-10、2026Q3、2026
        var key: String
        /// X 軸標籤
        var label: String
        var revenue: Double
        var lastYear: Double?
        /// 今年還沒結束的年度（只加到最新月份）
        var partial = false
    }

    /// 把月營收合併成季或年。季只取 3 個月都有的；年度取 12 個月都有的，加上今年到最新月份的累計。
    /// 「去年」都是同樣月份的合計，所以今年累計也能和去年同期比。
    private func revenueBars(_ months: [MonthRevenue], period: RevenuePeriod) -> [RevenueBar] {
        let byMonth = Dictionary(months.map { ($0.month, $0.revenue) }, uniquingKeysWith: { _, last in last })
        func sum(_ keys: [String]) -> Double? {
            let values = keys.compactMap { byMonth[$0] }
            return values.count == keys.count ? values.reduce(0, +) : nil
        }
        func key(_ year: Int, _ month: Int) -> String { "\(year)-\(month < 10 ? "0" : "")\(month)" }
        guard let latest = months.map(\.month).max(),
              let latestYear = Int(latest.prefix(4)), let latestMonth = Int(latest.suffix(2)),
              let first = months.map(\.month).min(), let firstYear = Int(first.prefix(4)) else { return [] }

        switch period {
        case .month:
            return months.suffix(12).map { item in
                RevenueBar(
                    key: item.month, label: "\(Int(item.month.suffix(2)) ?? 0)月", revenue: item.revenue,
                    lastYear: byMonth[ValuationEngine.shiftMonth(item.month, by: -12)]
                )
            }
        case .quarter:
            var bars: [RevenueBar] = []
            for year in firstYear...latestYear {
                for quarter in 1...4 {
                    let keys = (1...3).map { key(year, (quarter - 1) * 3 + $0) }
                    guard let revenue = sum(keys) else { continue }
                    let previous = sum(keys.map { ValuationEngine.shiftMonth($0, by: -12) })
                    bars.append(RevenueBar(key: "\(year)Q\(quarter)", label: "\(year % 100)Q\(quarter)", revenue: revenue, lastYear: previous))
                }
            }
            return Array(bars.suffix(8))
        case .year:
            var bars: [RevenueBar] = []
            for year in firstYear...latestYear {
                let last = year == latestYear ? latestMonth : 12
                let keys = (1...last).map { key(year, $0) }
                guard let revenue = sum(keys) else { continue }
                let previous = sum(keys.map { ValuationEngine.shiftMonth($0, by: -12) })
                let partial = last < 12
                bars.append(RevenueBar(
                    key: "\(year)", label: partial ? "\(year) 1–\(last)月" : "\(year)", revenue: revenue,
                    lastYear: previous, partial: partial
                ))
            }
            return Array(bars.suffix(4))
        }
    }

    private func growth(_ bar: RevenueBar?) -> Double? {
        guard let bar, let last = bar.lastYear, last > 0 else { return nil }
        return bar.revenue / last - 1
    }

    private func revenueCard(_ detail: StockDetail) -> some View {
        let months = detail.monthlyRevenue ?? []
        let bars = revenueBars(months, period: revenuePeriod)
        // 金額大的用億元，小公司用百萬元。
        let useHundredMillion = (bars.map(\.revenue).max() ?? 0) >= 1e9
        let divisor = useHundredMillion ? 1e8 : 1e6
        let unit = useHundredMillion ? "億元" : "百萬元"
        let yearBars = revenueBars(months, period: .year)
        let yearToDate = yearBars.last.flatMap { $0.partial ? growth($0) : nil }

        let items: [(String, Double?)]
        switch revenuePeriod {
        case .month:
            items = [
                (bars.last.map { "\(Int($0.key.suffix(2)) ?? 0) 月年增" } ?? "最新年增", growth(bars.last)),
                ("近 3 個月年增", ValuationEngine.revenueGrowth(months).map { $0 - 1 }),
                ("今年累計年增", yearToDate),
            ]
        case .quarter:
            let recent = bars.suffix(4)
            let current = recent.reduce(0) { $0 + $1.revenue }
            let previous = recent.compactMap(\.lastYear)
            items = [
                (bars.last.map { "\($0.label) 年增" } ?? "最新一季年增", growth(bars.last)),
                ("近 4 季年增", recent.count == 4 && previous.count == 4 ? current / previous.reduce(0, +) - 1 : nil),
                ("今年累計年增", yearToDate),
            ]
        case .year:
            let full = bars.last { !$0.partial }
            items = [
                (full.map { "\($0.key) 全年年增" } ?? "全年年增", growth(full)),
                ("今年累計年增", yearToDate),
            ]
        }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("營收").font(.headline)
                Spacer()
                Picker("期間", selection: $revenuePeriod) {
                    ForEach(RevenuePeriod.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
            }
            if bars.isEmpty {
                Text("沒有營收資料").foregroundStyle(.secondary)
            } else {
                Chart {
                    ForEach(bars) { bar in
                        BarMark(x: .value("期間", bar.key), y: .value("營收", bar.revenue / divisor))
                            .cornerRadius(4)
                            .foregroundStyle(Theme.accent.opacity(bar.partial ? 0.55 : 1).gradient)
                            .annotation(position: .top, spacing: 3) {
                                if revenuePeriod != .month {
                                    Text(Format.number(bar.revenue / divisor, digits: bar.revenue / divisor >= 100 ? 0 : 1))
                                        .font(.caption2.weight(.medium).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                    }
                    ForEach(bars.filter { $0.lastYear != nil }) { bar in
                        LineMark(x: .value("期間", bar.key), y: .value("去年同期", (bar.lastYear ?? 0) / divisor))
                            .foregroundStyle(Color.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            .interpolationMethod(.monotone)
                        PointMark(x: .value("期間", bar.key), y: .value("去年同期", (bar.lastYear ?? 0) / divisor))
                            .foregroundStyle(Color.secondary)
                            .symbolSize(14)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: bars.map(\.key)) { value in
                        AxisValueLabel {
                            if let key = value.as(String.self), let bar = bars.first(where: { $0.key == key }) {
                                Text(revenuePeriod == .month ? "\(Int(key.suffix(2)) ?? 0)" : bar.label)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3]))
                        AxisValueLabel()
                    }
                }
                .frame(height: 190)
                HStack(spacing: 14) {
                    legend(color: Theme.accent, text: revenuePeriod == .month ? "當月營收" : revenuePeriod == .quarter ? "單季營收" : "全年營收")
                    legend(color: .secondary, text: revenuePeriod == .month ? "去年同月" : "去年同期", dashed: true)
                    Spacer()
                    Text(unit)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if revenuePeriod == .year, bars.last?.partial == true {
                    Text("今年只累計到最新公布的月份，去年同期也取同樣的月份比較。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Divider()
                HStack(spacing: 10) {
                    ForEach(items, id: \.0) { item in growthItem(item.0, item.1) }
                }
            }
        }
        .card(padding: 18)
    }

    private func legend(color: Color, text: String, dashed: Bool = false) -> some View {
        HStack(spacing: 5) {
            if dashed {
                Rectangle().fill(color).frame(width: 12, height: 1.5)
            } else {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            }
            Text(text)
        }
    }

    private func growthItem(_ title: String, _ growth: Double?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            if let growth {
                Text("\(growth >= 0 ? "+" : "")\(Format.percent(growth))")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(Theme.change(growth))
            } else {
                Text("—").font(.headline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 股利

    private func dividendCard(_ stock: StockSummary, _ detail: StockDetail) -> some View {
        let years = Array(detail.dividends.suffix(10))
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("股利").font(.headline)
                Spacer()
                Text("每年現金股利 · 元").font(.caption).foregroundStyle(.secondary)
            }
            if years.isEmpty {
                Text("沒有配息紀錄").foregroundStyle(.secondary)
            } else {
                Chart(years, id: \.year) { year in
                    BarMark(x: .value("年", String(year.year)), y: .value("現金股利", year.cash), width: .fixed(26))
                        .cornerRadius(6)
                        .foregroundStyle(ValuationLabel.fairLow.color.gradient)
                        .annotation(position: .top, spacing: 4) {
                            Text(Format.number(year.cash))
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3]))
                        AxisValueLabel()
                    }
                }
                .chartXAxis {
                    AxisMarks { _ in AxisValueLabel() }
                }
                .frame(height: 170)
            }
            Divider()
            HStack(spacing: 10) {
                summaryItem("近 12 個月", Format.number(detail.cashDividendTTM))
                summaryItem("最近除權息", detail.latestExDividendDate ?? "—")
                summaryItem("今年配息次數", years.last.map { "\($0.payments) 次" } ?? "—")
            }
            if years.contains(where: { $0.stock > 0 }) {
                Text("另有股票股利：" + years.filter { $0.stock > 0 }
                    .map { "\($0.year) 年 \(Format.number($0.stock, digits: 2)) 元" }
                    .joined(separator: "、"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let note = detail.adjustmentNote {
                Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
            Text("依除權息日所在年份加總。").font(.caption2).foregroundStyle(.tertiary)
        }
        .card(padding: 18)
    }

    private func summaryItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 方法

    private func methodsCard(_ stock: StockSummary, _ detail: StockDetail) -> some View {
        let methods: [ValuationMethod]
        if stock.kind == .stock {
            methods = ValuationMethod.allCases
        } else {
            methods = detail.benchmark == nil ? [.dividend] : [.per]
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text("合理價怎麼算").font(.headline).padding(.bottom, 8)
            ForEach(Array(methods.enumerated()), id: \.element) { index, method in
                MethodRow(method: method, result: stock.valuation?.result(for: method), detail: detail, price: stock.close)
                if index < methods.count - 1 { Divider() }
            }
            Text("綜合合理價 = 各方法便宜 / 合理 / 昂貴價的中位數（股利法與預估殖利率法都看配息，合併成一票）；各方法合理價相差超過 2.5 倍時標為「估值分歧」。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        }
        .card(padding: 18)
    }
}

private struct MethodRow: View {
    var method: ValuationMethod
    var result: MethodResult?
    var detail: StockDetail
    var price: Double
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                HStack {
                    Text(method.title).font(.subheadline.weight(.semibold))
                    Spacer()
                    if let band = result?.band {
                        Text("\(Format.price(band.cheap)) · \(Format.price(band.fair)) · \(Format.price(band.expensive))")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("不適用").font(.subheadline).foregroundStyle(.tertiary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let result {
                        formulaRow(method.basisTitle, "\(Format.number(result.basis)) 元")
                        formulaRow(method.multipleTitle, "\(Format.number(result.multiples.cheap)) / \(Format.number(result.multiples.fair)) / \(Format.number(result.multiples.expensive))")
                        Text("價位 = \(method.basisTitle) × 倍數")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let note = result.note {
                            Label(note, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                        }
                    } else {
                        Text(reason).font(.caption).foregroundStyle(.secondary)
                    }
                    if let stats {
                        Text("歷史 \(stats.from) ～ \(stats.to)，\(stats.count) 個交易日，區間 \(Format.number(stats.min)) ～ \(Format.number(stats.max))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.bottom, 10)
            }
        }
    }

    private func formulaRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.subheadline.weight(.medium).monospacedDigit())
        }
    }

    private var stats: RatioStats? {
        switch method {
        case .per: return detail.perStats
        case .pbr: return detail.pbrStats
        case .dividend, .forwardYield: return nil
        }
    }

    private var reason: String {
        switch method {
        case .per: return "近 4 季 EPS 小於等於 0 或太小（本益比超過 100）、本益比歷史波動太大（景氣循環股）或不足，不計算。"
        case .dividend: return "近 5 年有 2 年以上沒配息、近 12 個月沒配息，或殖利率歷史不足（ETF：尚無完整年度配息），不計算。"
        case .forwardYield: return "需要近 4 季 EPS、近 3 個月與去年同期的月營收、穩定配息與 4 年以上的隔年殖利率歷史；金融業、虧損或 EPS 太小（本益比超過 100）不計算。"
        case .pbr: return "缺少本淨比或歷史不足，不計算。"
        }
    }
}
