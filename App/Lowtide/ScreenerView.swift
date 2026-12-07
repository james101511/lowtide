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
        case score = "價值分數"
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
    /// 只看可靠的估值：排除有警示（虧損、獲利或營收衰退、一次性獲利、折價不合常理）或信心低的。
    var onlyReliable = true
    var sort: Sort = .score

    static let highYield = ScreenerCriteria(scope: .all, minYield: 5, minConsecutiveYears: 5, sort: .yield)
    static let lowPER = ScreenerCriteria(scope: .stock, maxPER: 12, sort: .per)
    static let belowFair = ScreenerCriteria(scope: .all, value: .belowFair, sort: .score)
    static let cheapETF = ScreenerCriteria(scope: .etf, value: .belowFair, sort: .score)

    func matches(_ stock: StockSummary) -> Bool {
        switch scope {
        case .all: break
        case .stock: if stock.kind != .stock { return false }
        case .etf: if stock.kind != .etf { return false }
        }
        if value != .any {
            guard let valuation = stock.valuation, valuation.isConclusive else { return false }
            if onlyReliable, !valuation.isReliable { return false }
            let band = valuation.band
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
        case .score:
            // 價值分數：折價最多算 35% + 盈餘殖利率 + 現金殖利率；沒有分數的排最後。
            return stocks.sorted { ($0.valueScore ?? -.infinity) > ($1.valueScore ?? -.infinity) }
        case .discount:
            // 估值分歧的排在最後。
            func key(_ s: StockSummary) -> Double {
                guard let v = s.valuation, v.isConclusive else { return -.infinity }
                return v.discount
            }
            return stocks.sorted { key($0) > key($1) }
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

    private static let displayLimit = 100

    private struct Preset: Identifiable {
        var id: String { title }
        var title: String
        var symbol: String
        var criteria: ScreenerCriteria
    }

    private let presets = [
        Preset(title: "低於合理價", symbol: "arrow.down.circle", criteria: .belowFair),
        Preset(title: "高股息", symbol: "banknote", criteria: .highYield),
        Preset(title: "低本益比", symbol: "chart.bar", criteria: .lowPER),
        Preset(title: "便宜 ETF", symbol: "square.stack.3d.up", criteria: .cheapETF),
    ]

    var body: some View {
        let results = criteria.sorted(store.stocks.filter(criteria.matches))

        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                    presetStrip
                    filterCard
                    SectionTitle("結果", subtitle: results.count > Self.displayLimit
                                 ? "\(results.count) 檔，顯示前 \(Self.displayLimit) 檔"
                                 : "\(results.count) 檔") {
                        Menu {
                            Picker("排序", selection: $criteria.sort) {
                                ForEach(ScreenerCriteria.Sort.allCases) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            Label("依\(criteria.sort.rawValue)", systemImage: "arrow.up.arrow.down")
                                .font(.subheadline.weight(.medium))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    StockListCard(stocks: Array(results.prefix(Self.displayLimit)))
                    DataDateFooter(date: store.snapshot?.date)
                }
                .padding(Theme.pagePadding)
                .page()
            }
            .background(Theme.background)
            .navigationTitle("篩選")
            .navigationDestination(for: String.self) { StockDetailView(code: $0) }
        }
    }

    private var presetStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(presets) { preset in
                    let selected = criteria == preset.criteria
                    Button {
                        withAnimation(.snappy) { criteria = selected ? ScreenerCriteria() : preset.criteria }
                    } label: {
                        Label(preset.title, systemImage: preset.symbol)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .foregroundStyle(selected ? .white : .primary)
                            .background(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.card), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(selected ? 0 : 0.08)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 1)
        }
    }

    private var filterCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("條件").font(.headline)
                Spacer()
                if criteria != ScreenerCriteria() {
                    Button("清除") { withAnimation(.snappy) { criteria = ScreenerCriteria() } }
                        .font(.subheadline)
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.accent)
                }
            }

            Picker("範圍", selection: $criteria.scope) {
                ForEach(ScreenerCriteria.Scope.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Toggle(isOn: $criteria.onlyReliable) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("只看可靠估值").font(.subheadline)
                    Text("排除有警示（虧損、獲利或營收衰退、一次性獲利、需查證）或信心低的股票").font(.caption).foregroundStyle(.secondary)
                }
            }
            .tint(Theme.accent)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                FilterChip(title: "估值", selection: $criteria.value, active: criteria.value != .any,
                           options: ScreenerCriteria.ValueFilter.allCases.map { ($0.rawValue, $0) })
                FilterChip(title: "殖利率至少", selection: $criteria.minYield, active: criteria.minYield > 0,
                           options: [("不限", 0)] + [3.0, 4, 5, 6, 7, 8].map { ("\(Format.number($0, digits: 0))%", $0) })
                FilterChip(title: "本益比最高", selection: $criteria.maxPER, active: criteria.maxPER > 0,
                           options: [("不限", 0)] + [8.0, 10, 12, 15, 20, 25].map { (Format.number($0, digits: 0), $0) })
                FilterChip(title: "本淨比最高", selection: $criteria.maxPBR, active: criteria.maxPBR > 0,
                           options: [("不限", 0)] + [0.8, 1, 1.5, 2, 3].map { (Format.number($0, digits: 1), $0) })
                FilterChip(title: "連續配息至少", selection: $criteria.minConsecutiveYears, active: criteria.minConsecutiveYears > 0,
                           options: [("不限", 0)] + [3, 5, 8, 10].map { ("\($0) 年", $0) })
            }
        }
        .card(padding: 18)
    }
}

/// 一個條件方塊：左邊標題、右邊原生選單；有設定時以主色標示。
private struct FilterChip<Value: Hashable>: View {
    var title: String
    @Binding var selection: Value
    var active: Bool
    var options: [(String, Value)]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(active ? Theme.accent : .secondary)
            Picker(title, selection: $selection) {
                ForEach(options.indices, id: \.self) { index in
                    Text(options[index].0).tag(options[index].1)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .tint(active ? Theme.accent : .primary)
            #if os(iOS)
            .padding(.leading, -12)
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(active ? Theme.accent.opacity(0.10) : Theme.subtleFill,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(active ? Theme.accent.opacity(0.4) : .clear)
        )
    }
}
