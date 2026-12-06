import SwiftUI
import UniformTypeIdentifiers
import LowtideCore

struct WatchlistView: View {
    @Environment(MarketStore.self) private var store
    @Environment(Watchlist.self) private var watchlist
    @State private var exporting = false
    @State private var importing = false
    @State private var editing = false
    @State private var importMessage: String?

    private var stocks: [StockSummary] { watchlist.codes.compactMap(store.stock) }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                    if watchlist.codes.isEmpty {
                        emptyState
                    } else {
                        summaryCard
                        SectionTitle("我的自選", subtitle: "\(watchlist.codes.count) 檔") {
                            Button(editing ? "完成" : "編輯") { withAnimation(.snappy) { editing.toggle() } }
                                .font(.subheadline.weight(.medium))
                                .buttonStyle(.plain)
                                .foregroundStyle(Theme.accent)
                        }
                        if editing {
                            editList
                        } else {
                            StockListCard(stocks: stocks)
                        }
                    }
                    DataDateFooter(date: store.snapshot?.date)
                }
                .padding(Theme.pagePadding)
                .page()
            }
            .background(Theme.background)
            .navigationTitle("自選")
            .navigationDestination(for: String.self) { StockDetailView(code: $0) }
            .refreshable { await store.refresh() }
            .toolbar {
                ToolbarItem {
                    Menu {
                        Button("匯出自選股…", systemImage: "square.and.arrow.up") { exporting = true }
                            .disabled(watchlist.codes.isEmpty)
                        Button("匯入自選股…", systemImage: "square.and.arrow.down") { importing = true }
                    } label: {
                        Label("匯出 / 匯入", systemImage: "arrow.up.arrow.down.circle")
                    }
                }
            }
            .fileExporter(
                isPresented: $exporting,
                document: WatchlistDocument(codes: watchlist.codes),
                contentType: .json,
                defaultFilename: "lowtide-watchlist"
            ) { _ in }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                importMessage = importWatchlist(result)
            }
            .alert("匯入自選股", isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })) {
                Button("好") { importMessage = nil }
            } message: {
                Text(importMessage ?? "")
            }
        }
    }

    /// 自選股的估值分布，像資產配置。
    private var summaryCard: some View {
        let counts = Dictionary(grouping: stocks.compactMap(\.valuation), by: \.label).mapValues(\.count)
        let up = stocks.filter { $0.change > 0 }.count
        let down = stocks.filter { $0.change < 0 }.count
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("自選股估值").font(.subheadline).foregroundStyle(.secondary)
                    Text("\((counts[.cheap] ?? 0) + (counts[.fairLow] ?? 0)) / \(stocks.count) 檔低於合理價")
                        .font(.title2.weight(.bold))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("今日").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text("▲ \(up)").foregroundStyle(Theme.up)
                        Text("▼ \(down)").foregroundStyle(Theme.down)
                    }
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                }
            }
            DistributionBar(counts: counts)
        }
        .card(padding: 18)
    }

    private var editList: some View {
        VStack(spacing: 0) {
            ForEach(Array(watchlist.codes.enumerated()), id: \.element) { index, code in
                HStack(spacing: 12) {
                    Button {
                        withAnimation(.snappy) { watchlist.remove(atOffsets: IndexSet(integer: index)) }
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(Theme.up).font(.title3)
                    }
                    .buttonStyle(.plain)
                    Text(store.stock(code)?.name ?? code).font(.body.weight(.medium))
                    Text(code).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        withAnimation(.snappy) { watchlist.move(fromOffsets: IndexSet(integer: index), toOffset: max(index - 1, 0)) }
                    } label: {
                        Image(systemName: "arrow.up").font(.subheadline)
                    }
                    .buttonStyle(.plain)
                    .disabled(index == 0)
                    Button {
                        withAnimation(.snappy) { watchlist.move(fromOffsets: IndexSet(integer: index), toOffset: index + 2) }
                    } label: {
                        Image(systemName: "arrow.down").font(.subheadline)
                    }
                    .buttonStyle(.plain)
                    .disabled(index == watchlist.codes.count - 1)
                }
                .padding(.vertical, 12)
                if index < watchlist.codes.count - 1 { Divider() }
            }
        }
        .card(padding: 14)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.12))
                Image(systemName: "star").font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            .frame(width: 64, height: 64)
            Text("還沒有自選股").font(.headline)
            Text("在個股頁按右上角的星號，就會出現在這裡。\n也可以從其他裝置匯出後在這裡匯入。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("匯入自選股") { importing = true }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .card()
    }

    private func importWatchlist(_ result: Result<URL, Error>) -> String {
        do {
            let url = try result.get()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let payload = try JSONDecoder().decode(WatchlistDocument.Payload.self, from: data)
            let before = watchlist.codes.count
            watchlist.merge(payload.codes)
            return "新增 \(watchlist.codes.count - before) 檔，目前共 \(watchlist.codes.count) 檔。"
        } catch {
            return "無法讀取檔案：\(error.localizedDescription)"
        }
    }
}
