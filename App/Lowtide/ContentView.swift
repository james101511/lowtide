import SwiftUI

struct ContentView: View {
    @Environment(MarketStore.self) private var store
    @Environment(Watchlist.self) private var watchlist
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("acceptedDisclaimer") private var acceptedDisclaimer = false

    var body: some View {
        TabView {
            OverviewView()
                .tabItem { Label("總覽", systemImage: "chart.pie") }
            ScreenerView()
                .tabItem { Label("篩選", systemImage: "slider.horizontal.3") }
            WatchlistView()
                .tabItem { Label("自選", systemImage: "star") }
            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape") }
        }
        .tint(Theme.accent)
        .fontDesign(.rounded)
        .task { await store.refresh() }
        // 從背景切回來時重新下載，避免一直看到舊資料。
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.refresh() } }
        }
        // 自選與最近看過的即時價：盤中每 30 秒，收盤後每 10 分鐘。
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await store.refreshLive(watchlist.codes + watchlist.recent)
                try? await Task.sleep(for: .seconds(MarketHours.isOpen ? 30 : 600))
            }
        }
        .sheet(isPresented: Binding(get: { !acceptedDisclaimer }, set: { _ in })) {
            DisclaimerSheet { acceptedDisclaimer = true }
                .interactiveDismissDisabled()
        }
    }
}

struct DisclaimerSheet: View {
    var onAccept: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.12))
                Image(systemName: "water.waves")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 64, height: 64)

            VStack(alignment: .leading, spacing: 8) {
                Text("歡迎使用 Lowtide")
                    .font(.title2.bold())
                Text("潮水退去，才看得到被低估的好公司。")
                    .foregroundStyle(.secondary)
            }

            Text(Disclaimer.text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(14)
                .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Spacer(minLength: 0)

            Button(action: onAccept) {
                Text("我了解，開始使用")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .padding(28)
        .frame(minWidth: 380, minHeight: 440)
        .tint(Theme.accent)
        .fontDesign(.rounded)
    }
}

enum Disclaimer {
    static let text = """
    Lowtide 依公開資料與固定公式計算「便宜 / 合理 / 昂貴」價位，只描述公式結果，不構成任何投資建議。

    合理價每個交易日收盤後更新一次；自選、最近看過與個股頁的價格取自證交所盤中行情。資料可能延遲或有誤，請以證交所、櫃買中心與公開資訊觀測站公告為準。投資前請自行判斷並承擔風險。
    """
}
