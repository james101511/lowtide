import SwiftUI
import LowtideCore

struct ScreenerCriteria: Equatable {
    enum Scope: String, CaseIterable, Identifiable {
        case all = "全部", stock = "股票", etf = "ETF"
        var id: String { rawValue }
    }

    enum ValueFilter: String, CaseIterable, Identifiable {
        case any = "不限"
        case belowExpensive = "低於昂貴價"
        case belowFair = "低於合理價"
        case belowCheap = "低於便宜價"
        var id: String { rawValue }
    }

    enum Sort: String, CaseIterable, Identifiable {
        case discount = "折價率"
        case yield = "殖利率"
        case per = "本益比"
        case volume = "成交量"
        var id: String { rawValue }
    }

    var scope: Scope = .all
    var value: ValueFilter = .any
    /// 0 = 不限
    var minYield: Double = 0
    var maxPER: Double = 0
    var maxPBR: Double = 0
    var minConsecutiveYears: Int = 0
    var sort: Sort = .discount

    static let highYield = ScreenerCriteria(scope: .all, minYield: 5, minConsecutiveYears: 5, sort: .yield)
    static let lowPER = ScreenerCriteria(scope: .stock, maxPER: 12, sort: .per)
    static let belowFair = ScreenerCriteria(scope: .all, value: .belowFair, sort: .discount)

    func matches(_ stock: StockSummary) -> Bool {
        switch scope {
        case .all: break
        case .stock: if stock.kind != .stock { return false }
        case .etf: if stock.kind != .etf { return false }
        }
        if value != .any {
            guard let band = stock.valuation?.band else { return false }
            switch value {
            case .any: break
            case .belowExpensive: if stock.close > band.expensive { return false }
            case .belowFair: if stock.close > band.fair { return false }
            case .belowCheap: if stock.close > band.cheap { return false }
            }
        }
        if minYield > 0, (stock.dividendYield ?? 0) < minYield { return false }
        if maxPER > 0 {
            guard let per = stock.per, per <= maxPER else { return false }
        }
        if maxPBR > 0 {
            guard let pbr = stock.pbr, pbr <= maxPBR else { return false }
        }
        if minConsecutiveYears > 0, (stock.consecutiveDividendYears ?? 0) < minConsecutiveYears { return false }
        return true
    }

    func sorted(_ stocks: [StockSummary]) -> [StockSummary] {
        switch sort {
        case .discount:
            return stocks.sorted { ($0.valuation?.discount ?? -.infinity) > ($1.valuation?.discount ?? -.infinity) }
        case .yield:
            return stocks.sorted { ($0.dividendYield ?? 0) > ($1.dividendYield ?? 0) }
        case .per:
            return stocks.sorted { ($0.per ?? .infinity) < ($1.per ?? .infinity) }
        case .volume:
            return stocks.sorted { $0.volume > $1.volume }
        }
    }
}

struct ScreenerView: View {
    @Environment(MarketStore.self) private var store
    @State private var criteria = ScreenerCriteria()

    private static let displayLimit = 200

    var body: some View {
        let results = criteria.sorted(store.stocks.filter(criteria.matches))

        NavigationStack {
            List {
                Section {
                    Picker("範圍", selection: $criteria.scope) {
                        ForEach(ScreenerCriteria.Scope.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("估值", selection: $criteria.value) {
                        ForEach(ScreenerCriteria.ValueFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Stepper(value: $criteria.minYield, in: 0...15, step: 0.5) {
                        thresholdLabel("殖利率至少", criteria.minYield == 0 ? "不限" : "\(Format.number(criteria.minYield, digits: 1))%")
                    }
                    Stepper(value: $criteria.maxPER, in: 0...50, step: 1) {
                        thresholdLabel("本益比最高", criteria.maxPER == 0 ? "不限" : Format.number(criteria.maxPER, digits: 0))
                    }
                    Stepper(value: $criteria.maxPBR, in: 0...10, step: 0.1) {
                        thresholdLabel("本淨比最高", criteria.maxPBR == 0 ? "不限" : Format.number(criteria.maxPBR, digits: 1))
                    }
                    Stepper(value: $criteria.minConsecutiveYears, in: 0...15) {
                        thresholdLabel("連續配息至少", criteria.minConsecutiveYears == 0 ? "不限" : "\(criteria.minConsecutiveYears) 年")
                    }
                    Picker("排序", selection: $criteria.sort) {
                        ForEach(ScreenerCriteria.Sort.allCases) { Text($0.rawValue).tag($0) }
                    }
                } header: {
                    HStack {
                        Text("條件")
                        Spacer()
                        Menu("預設策略") {
                            Button("高股息（殖利率 ≥ 5%、連續配息 ≥ 5 年）") { criteria = .highYield }
                            Button("低本益比（本益比 ≤ 12）") { criteria = .lowPER }
                            Button("低於合理價") { criteria = .belowFair }
                            Divider()
                            Button("清除條件") { criteria = ScreenerCriteria() }
                        }
                        .font(.caption)
                    }
                }

                Section {
                    ForEach(results.prefix(Self.displayLimit)) { stock in
                        NavigationLink(value: stock.code) { StockRow(stock: stock) }
                    }
                } header: {
                    Text(results.count > Self.displayLimit
                         ? "結果 \(results.count) 檔（顯示前 \(Self.displayLimit) 檔）"
                         : "結果 \(results.count) 檔")
                } footer: {
                    DataDateFooter(date: store.snapshot?.date)
                }
            }
            .navigationTitle("篩選")
            .navigationDestination(for: String.self) { code in
                StockDetailView(code: code)
            }
        }
    }

    private func thresholdLabel(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}
