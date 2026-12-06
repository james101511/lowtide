import SwiftUI
import Charts
import LowtideCore

struct StockDetailView: View {
    let code: String

    @Environment(MarketStore.self) private var store
    @Environment(Watchlist.self) private var watchlist
    @State private var detail: StockDetail?
    @State private var loadError: String?

    var body: some View {
        Group {
            if let stock = store.stock(code) {
                content(stock)
            } else {
                ContentUnavailableView("找不到 \(code)", systemImage: "questionmark.circle")
            }
        }
        .navigationTitle(store.stock(code)?.name ?? code)
        .toolbar {
            ToolbarItem {
                Button {
                    watchlist.toggle(code)
                } label: {
                    Label(watchlist.contains(code) ? "移出自選" : "加入自選",
                          systemImage: watchlist.contains(code) ? "star.fill" : "star")
                }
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

    private func content(_ stock: StockSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header(stock)
                valuationCard(stock)
                if let detail {
                    if stock.kind == .stock { epsSection(detail) }
                    dividendSection(stock, detail)
                    methodsSection(stock, detail)
                } else if let loadError {
                    Label(loadError, systemImage: "info.circle").foregroundStyle(.secondary)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
                DataDateFooter(date: store.snapshot?.date)
            }
            .padding()
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: 標頭

    private func header(_ stock: StockSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(stock.code).font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                Text(stock.market.title).font(.caption).foregroundStyle(.secondary)
                if let industry = stock.industry { Text(industry).font(.caption).foregroundStyle(.secondary) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Format.price(stock.close)).font(.system(size: 36, weight: .bold).monospacedDigit())
                Text(Format.change(stock.change))
                    .font(.title3.monospacedDigit())
                    .foregroundStyle(changeColor(stock.change))
            }
            HStack(spacing: 16) {
                metric("本益比", Format.number(stock.per))
                metric("本淨比", Format.number(stock.pbr))
                metric("殖利率", Format.percentNumber(stock.dividendYield))
                metric("成交量", "\(Format.lots(stock.volume)) 張")
            }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.monospacedDigit())
        }
    }

    // MARK: 估值卡

    private func valuationCard(_ stock: StockSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("合理價").font(.headline)
                Spacer()
                LabelBadge(label: stock.valuation?.label)
            }
            if let valuation = stock.valuation {
                ValuationBar(band: valuation.band, price: stock.close)
                Text(valuation.discount >= 0
                     ? "現價比合理價低 \(Format.percent(valuation.discount))"
                     : "現價比合理價高 \(Format.percent(-valuation.discount))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if stock.kind == .etf {
                    Text("ETF 只用股利法估值。").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(stock.detailUpdatedAt == nil
                     ? "明細尚未回補，暫時無法估值。"
                     : "資料不足，無法估值（例如虧損、配息不穩定或上市時間太短）。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: EPS

    private func epsSection(_ detail: StockDetail) -> some View {
        let quarters = Array(detail.quarterlyEPS.suffix(8))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("EPS（單季）").font(.headline)
                Spacer()
                if let ttm = ValuationEngine.ttmEPS(detail.quarterlyEPS) {
                    Text("近 4 季合計 \(Format.number(ttm)) 元").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if quarters.isEmpty {
                Text("沒有 EPS 資料").foregroundStyle(.secondary)
            } else {
                Chart(quarters, id: \.period) { quarter in
                    BarMark(x: .value("季", quarter.period), y: .value("EPS", quarter.eps))
                        .foregroundStyle(quarter.eps >= 0 ? Color.accentColor : Color.green)
                        .annotation(position: quarter.eps >= 0 ? .top : .bottom) {
                            Text(Format.number(quarter.eps)).font(.caption2).foregroundStyle(.secondary)
                        }
                }
                .chartYAxis { AxisMarks(position: .leading) }
                .frame(height: 180)
            }
            let annual = Array(detail.annualEPS.suffix(5).reversed())
            if !annual.isEmpty {
                Grid(alignment: .trailing, horizontalSpacing: 20, verticalSpacing: 6) {
                    GridRow {
                        Text("年度").gridColumnAlignment(.leading)
                        Text("EPS")
                        Text("年增率")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(annual.enumerated()), id: \.offset) { index, item in
                        let previous = index + 1 < annual.count ? annual[index + 1].eps : nil
                        GridRow {
                            Text(String(item.year)).gridColumnAlignment(.leading)
                            Text(Format.number(item.eps))
                            Text(previous.flatMap { $0 > 0 ? Format.percent((item.eps - $0) / $0) : nil } ?? "—")
                        }
                        .font(.subheadline.monospacedDigit())
                    }
                }
            }
        }
    }

    // MARK: 股利

    private func dividendSection(_ stock: StockSummary, _ detail: StockDetail) -> some View {
        let years = Array(detail.dividends.suffix(10).reversed())
        return VStack(alignment: .leading, spacing: 10) {
            Text("股利").font(.headline)
            HStack(spacing: 16) {
                metric("連續配息", stock.consecutiveDividendYears.map { "\($0) 年" } ?? "—")
                metric("近 12 個月現金股利", Format.number(detail.cashDividendTTM))
                metric("最近除權息日", detail.latestExDividendDate ?? "—")
            }
            if years.isEmpty {
                Text("沒有配息紀錄").foregroundStyle(.secondary)
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 20, verticalSpacing: 6) {
                    GridRow {
                        Text("年度").gridColumnAlignment(.leading)
                        Text("現金股利")
                        Text("股票股利")
                        Text("配息次數")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(years, id: \.year) { year in
                        GridRow {
                            Text(String(year.year)).gridColumnAlignment(.leading)
                            Text(Format.number(year.cash, digits: 3))
                            Text(year.stock > 0 ? Format.number(year.stock, digits: 3) : "—")
                            Text("\(year.payments)")
                        }
                        .font(.subheadline.monospacedDigit())
                    }
                }
                Text("依除權息日所在年份加總。").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: 估值方法明細

    private func methodsSection(_ stock: StockSummary, _ detail: StockDetail) -> some View {
        let methods: [ValuationMethod] = stock.kind == .etf ? [.dividend] : ValuationMethod.allCases
        return VStack(alignment: .leading, spacing: 10) {
            Text("合理價怎麼算").font(.headline)
            ForEach(methods, id: \.self) { method in
                MethodRow(method: method, result: stock.valuation?.result(for: method), detail: detail)
            }
            Text("綜合合理價 = 各方法價位的中位數。").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct MethodRow: View {
    var method: ValuationMethod
    var result: MethodResult?
    var detail: StockDetail

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                if let result {
                    Text("\(method.basisTitle)：\(Format.number(result.basis, digits: 2)) 元")
                    Text("\(method.multipleTitle)：\(Format.number(result.multiples.cheap)) / \(Format.number(result.multiples.fair)) / \(Format.number(result.multiples.expensive))")
                    Text("價位 = \(method.basisTitle) × 倍數")
                    if let note = result.note { Text(note).foregroundStyle(.orange) }
                } else {
                    Text(reason)
                }
                if let stats = stats {
                    Text("歷史區間 \(stats.from) ～ \(stats.to)，共 \(stats.count) 個交易日，最低 \(Format.number(stats.min))、最高 \(Format.number(stats.max))")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .padding(.top, 4)
        } label: {
            HStack {
                Text(method.title)
                Spacer()
                if let band = result?.band {
                    Text("\(Format.price(band.cheap)) / \(Format.price(band.fair)) / \(Format.price(band.expensive))")
                        .font(.subheadline.monospacedDigit())
                } else {
                    Text("不適用").foregroundStyle(.secondary)
                }
            }
        }
    }

    private var stats: RatioStats? {
        switch method {
        case .per: return detail.perStats
        case .pbr: return detail.pbrStats
        case .dividend: return nil
        }
    }

    private var reason: String {
        switch method {
        case .per: return "近 4 季 EPS 小於等於 0，或本益比歷史不足，不計算。"
        case .dividend: return "近 5 年有 2 年以上沒配息（ETF：尚無完整年度配息），不計算。"
        case .pbr: return "缺少本淨比或歷史不足，不計算。"
        }
    }
}
