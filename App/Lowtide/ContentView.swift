import SwiftUI

struct ContentView: View {
    @Environment(MarketStore.self) private var store
    @AppStorage("acceptedDisclaimer") private var acceptedDisclaimer = false

    var body: some View {
        TabView {
            SearchView()
                .tabItem { Label("搜尋", systemImage: "magnifyingglass") }
            ScreenerView()
                .tabItem { Label("篩選", systemImage: "line.3.horizontal.decrease.circle") }
            WatchlistView()
                .tabItem { Label("自選", systemImage: "star") }
            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape") }
        }
        .task { await store.refresh() }
        .sheet(isPresented: Binding(get: { !acceptedDisclaimer }, set: { _ in })) {
            DisclaimerSheet { acceptedDisclaimer = true }
                .interactiveDismissDisabled()
        }
    }
}

struct DisclaimerSheet: View {
    var onAccept: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("使用前請先閱讀")
                .font(.title2.bold())
            Text(Disclaimer.text)
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: onAccept) {
                Text("我了解")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(24)
        .frame(minWidth: 360, minHeight: 360)
    }
}

enum Disclaimer {
    static let text = """
    Lowtide 依公開資料與固定公式計算「便宜 / 合理 / 昂貴」價位，只描述公式結果，不構成任何投資建議。

    資料每個交易日收盤後更新一次，可能延遲或有誤，請以證交所、櫃買中心與公開資訊觀測站公告為準。投資前請自行判斷並承擔風險。
    """
}
