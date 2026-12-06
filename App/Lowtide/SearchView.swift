import SwiftUI
import LowtideCore

struct SearchView: View {
    @Environment(MarketStore.self) private var store
    @Environment(Watchlist.self) private var watchlist
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    if let message = store.errorMessage {
                        Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    }
                    if !watchlist.recent.isEmpty {
                        Section {
                            ForEach(watchlist.recent.compactMap(store.stock), id: \.code) { stock in
                                NavigationLink(value: stock.code) { StockRow(stock: stock) }
                            }
                        } header: {
                            HStack {
                                Text("最近看過")
                                Spacer()
                                Button("清除") { watchlist.clearRecent() }.font(.caption)
                            }
                        }
                    } else {
                        Section {
                            Text("輸入代號或名稱，例如 2330、台積、0056、高股息")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    let results = store.search(query)
                    if results.isEmpty {
                        Text(store.snapshot == nil ? "資料載入中…" : "找不到「\(query)」")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(results) { stock in
                        NavigationLink(value: stock.code) { StockRow(stock: stock) }
                    }
                }
            }
            .navigationTitle("Lowtide")
            .searchable(text: $query, prompt: "代號、名稱或產業")
            .navigationDestination(for: String.self) { code in
                StockDetailView(code: code)
            }
            .refreshable { await store.refresh() }
            .overlay {
                if store.isLoading && store.snapshot == nil { ProgressView("下載資料中…") }
            }
        }
    }
}
