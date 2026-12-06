import SwiftUI
import LowtideCore

/// 首頁：市場估值分布、自選股、今日最低估與高股息；上方搜尋。
struct OverviewView: View {
    @Environment(MarketStore.self) private var store
    @Environment(Watchlist.self) private var watchlist
    @State private var query = ""

    /// 成交量至少 100 張才列入排行，避開冷門股。
    private static let minimumVolume: Double = 100_000

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                    if query.isEmpty {
                        dashboard
                    } else {
                        searchResults
                    }
                }
                .padding(Theme.pagePadding)
                .page()
            }
            .background(Theme.background)
            .navigationTitle("Lowtide")
            .searchable(text: $query, prompt: "代號、名稱或產業，例如 2330、台積、0056")
            .navigationDestination(for: String.self) { StockDetailView(code: $0) }
            .refreshable { await store.refresh() }
            .overlay {
                if store.isLoading && store.snapshot == nil {
                    ProgressView("下載資料中…")
                }
            }
        }
    }

    // MARK: 首頁

    @ViewBuilder
    private var dashboard: some View {
        heroCard

        if let message = store.errorMessage {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)
                .card()
        }

        if !watchlist.codes.isEmpty {
            SectionTitle("自選股", subtitle: "\(watchlist.codes.count) 檔")
            watchlistStrip
        }

        if !watchlist.recent.isEmpty {
            SectionTitle("最近看過") {
                Button("清除") { watchlist.clearRecent() }
                    .font(.subheadline)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
            }
            StockListCard(stocks: Array(watchlist.recent.compactMap(store.stock).prefix(5)))
        }

        SectionTitle("今日最低估", subtitle: "現價低於合理價最多，成交量 100 張以上，排除有警示或低信心的估值")
        StockListCard(stocks: mostUndervalued, emptyText: "明細回補中，稍後會有更多估值")

        SectionTitle("高股息", subtitle: "殖利率最高，且連續配息 5 年以上")
        StockListCard(stocks: highYield)

        DataDateFooter(date: store.snapshot?.date)
    }

    private var heroCard: some View {
        let valued = store.stocks.compactMap(\.valuation)
        let counts = Dictionary(grouping: valued, by: \.label).mapValues(\.count)
        let belowAll = valued.filter { $0.label == .cheap || $0.label == .fairLow }
        let below = belowAll.filter(\.isReliable).count
        let traps = belowAll.count - below

        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("市場估值", systemImage: "water.waves")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text(store.snapshot?.date ?? "—")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(below)")
                    .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                Text("檔低於合理價（共 \(valued.count) 檔有估值，\(store.stocks.count) 檔股票與 ETF）")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                if traps > 0 {
                    Label("另有 \(traps) 檔看似便宜但有警示或信心低，已排除", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            DistributionBar(counts: counts)
                .padding(14)
                .background(.white.opacity(0.95), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .environment(\.colorScheme, .light)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Theme.accent, Theme.accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: Theme.corner + 4, style: .continuous)
        )
    }

    private var watchlistStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(watchlist.codes.compactMap(store.stock), id: \.code) { stock in
                    NavigationLink(value: stock.code) {
                        WatchCard(stock: stock)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 1)
        }
    }

    private var mostUndervalued: [StockSummary] {
        store.stocks
            .filter { $0.volume >= Self.minimumVolume && $0.valuation?.isReliable == true && ($0.valuation?.discount ?? -1) > 0 }
            .sorted { ($0.valuation?.discount ?? 0) > ($1.valuation?.discount ?? 0) }
            .prefix(8)
            .map { $0 }
    }

    private var highYield: [StockSummary] {
        store.stocks
            .filter { $0.volume >= Self.minimumVolume && ($0.consecutiveDividendYears ?? 0) >= 5 }
            .sorted { ($0.dividendYield ?? 0) > ($1.dividendYield ?? 0) }
            .prefix(8)
            .map { $0 }
    }

    // MARK: 搜尋

    @ViewBuilder
    private var searchResults: some View {
        let results = store.search(query)
        SectionTitle("搜尋結果", subtitle: results.isEmpty ? nil : "\(results.count) 檔")
        StockListCard(
            stocks: results,
            emptyText: store.snapshot == nil ? "資料載入中…" : "找不到「\(query)」"
        )
    }
}

/// 自選股橫向小卡。
private struct WatchCard: View {
    var stock: StockSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StockAvatar(stock: stock, size: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text(stock.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(stock.code).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text(Format.price(stock.close))
                .font(.title3.weight(.bold).monospacedDigit())
            HStack {
                Text(Format.change(stock.change))
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(Theme.change(stock.change))
                Spacer()
                LabelBadge(label: stock.valuation?.label, compact: true)
            }
        }
        .frame(width: 168)
        .card(padding: 14)
    }
}
