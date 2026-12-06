import SwiftUI
import UniformTypeIdentifiers
import LowtideCore

struct WatchlistView: View {
    @Environment(MarketStore.self) private var store
    @Environment(Watchlist.self) private var watchlist
    @State private var exporting = false
    @State private var importing = false
    @State private var importMessage: String?

    var body: some View {
        NavigationStack {
            List {
                if watchlist.codes.isEmpty {
                    Text("在個股頁按星號加入自選股。")
                        .foregroundStyle(.secondary)
                }
                ForEach(watchlist.codes, id: \.self) { code in
                    NavigationLink(value: code) {
                        if let stock = store.stock(code) {
                            StockRow(stock: stock)
                        } else {
                            Text("\(code)（今日無資料）").foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { watchlist.remove(atOffsets: $0) }
                .onMove { watchlist.move(fromOffsets: $0, toOffset: $1) }
            }
            .navigationTitle("自選")
            .navigationDestination(for: String.self) { code in
                StockDetailView(code: code)
            }
            .refreshable { await store.refresh() }
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                #endif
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
