import SwiftUI

@main
struct LowtideApp: App {
    @State private var store = MarketStore()
    @State private var watchlist = Watchlist()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                .environment(watchlist)
                #if os(macOS)
                .frame(minWidth: 720, minHeight: 560)
                #endif
        }
    }
}
