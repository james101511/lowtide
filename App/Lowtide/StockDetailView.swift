import SwiftUI
import Charts
import LowtideCore

struct StockDetailView: View {
    let code: String

    @Environment(MarketStore.self) private var store
    @Environment(Watchlist.self) private var watchlist
    @State private var detail: StockDetail?
    @State private var loadError: String?
    @AppStorage("revenuePeriod") private var revenuePeriod: ChartPeriod = .month
    @AppStorage("epsPeriod") private var epsPeriod: ChartPeriod = .quarter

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
        let bars = PeriodBars.eps(detail.quarterlyEPS, period: epsPeriod)
        let stats: [PeriodStat]
        switch epsPeriod {
        case .month, .quarter:
            let recent = detail.quarterlyEPS.suffix(4)
            let previous = detail.quarterlyEPS.dropLast(4).suffix(4)
            let current = recent.reduce(0) { $0 + $1.eps }
            let before = previous.reduce(0) { $0 + $1.eps }
            stats = [
                .growth(bars.last.map { "\($0.label) 年增" } ?? "最新一季年增", bars.last?.growth),
                PeriodStat(title: "近 4 季 EPS", text: recent.count == 4 ? Format.number(current) : "—"),
                .growth("近 4 季年增", recent.count == 4 && previous.count == 4 && before > 0 ? current / before - 1 : nil),
            ]
        case .year:
            let full = bars.last { !$0.partial }
            // 和「季」同樣的位置放同樣種類的數字（成長、數值、成長），切換時才不會跳。
            stats = [
                .growth(full.map { "\($0.key) 全年年增" } ?? "全年年增", full?.growth),
                PeriodStat(title: full.map { "\($0.key) 全年 EPS" } ?? "全年 EPS", text: full.map { Format.number($0.value) } ?? "—"),
                .growth("今年累計年增", bars.last.flatMap { $0.partial ? $0.growth : nil }),
            ]
        }
        return PeriodChartCard(
            title: "每股盈餘",
            options: [.quarter, .year],
            period: $epsPeriod,
            bars: bars,
            showValues: true,
            format: { Format.number($0) },
            barLegend: epsPeriod == .year ? "全年 EPS" : "單季 EPS",
            lastYearLegend: "去年同期",
            unit: "元",
            stats: stats,
            emptyText: "沒有 EPS 資料"
        )
    }

    // MARK: 營收

    private func revenueCard(_ detail: StockDetail) -> some View {
        let months = detail.monthlyRevenue ?? []
        let raw = PeriodBars.revenue(months, period: revenuePeriod)
        // 金額大的用億元，小公司用百萬元。
        let useHundredMillion = (raw.map(\.value).max() ?? 0) >= 1e9
        let divisor = useHundredMillion ? 1e8 : 1e6
        let bars = raw.map { bar in
            var scaled = bar
            scaled.value /= divisor
            scaled.lastYear = bar.lastYear.map { $0 / divisor }
            return scaled
        }
        let yearBars = PeriodBars.revenue(months, period: .year)
        let yearToDate = yearBars.last.flatMap { $0.partial ? $0.growth : nil }

        let stats: [PeriodStat]
        switch revenuePeriod {
        case .month:
            stats = [
                .growth(bars.last.map { "\($0.label) 月年增" } ?? "最新年增", bars.last?.growth),
                .growth("近 3 個月年增", ValuationEngine.revenueGrowth(months).map { $0 - 1 }),
                .growth("今年累計年增", yearToDate),
            ]
        case .quarter:
            let recent = bars.suffix(4)
            let previous = recent.compactMap(\.lastYear)
            let current = recent.reduce(0) { $0 + $1.value }
            stats = [
                .growth(bars.last.map { "\($0.label) 年增" } ?? "最新一季年增", bars.last?.growth),
                .growth("近 4 季年增", recent.count == 4 && previous.count == 4 ? current / previous.reduce(0, +) - 1 : nil),
                .growth("今年累計年增", yearToDate),
            ]
        case .year:
            let full = bars.filter { !$0.partial }
            var average: Double?
            if let first = full.first, let last = full.last, full.count >= 2, first.value > 0 {
                average = pow(last.value / first.value, 1 / Double(full.count - 1)) - 1
            }
            stats = [
                .growth(full.last.map { "\($0.key) 全年年增" } ?? "全年年增", full.last?.growth),
                .growth("今年累計年增", yearToDate),
                .growth(full.count >= 2 ? "近 \(full.count - 1) 年平均年增" : "平均年增", average),
            ]
        }
        let legendText: String
        switch revenuePeriod {
        case .month: legendText = "當月營收"
        case .quarter: legendText = "單季營收"
        case .year: legendText = "全年營收"
        }
        return PeriodChartCard(
            title: "營收",
            options: ChartPeriod.allCases,
            period: $revenuePeriod,
            bars: bars,
            showValues: revenuePeriod != .month,
            format: { Format.number($0, digits: $0 >= 100 ? 0 : 1) },
            barLegend: legendText,
            lastYearLegend: revenuePeriod == .month ? "去年同月" : "去年同期",
            unit: useHundredMillion ? "億元" : "百萬元",
            stats: stats,
            emptyText: "沒有營收資料"
        )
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
