import SwiftUI

struct SettingsView: View {
    @Environment(MarketStore.self) private var store
    @State private var baseURL = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("資料") {
                    LabeledContent("資料日期", value: store.snapshot?.date ?? "—")
                    LabeledContent("股票與 ETF", value: "\(store.stocks.count) 檔")
                    LabeledContent("有合理價", value: "\(store.stocks.filter { $0.valuation != nil }.count) 檔")
                    if let message = store.errorMessage {
                        Text(message).foregroundStyle(.orange)
                    }
                    Button(store.isLoading ? "更新中…" : "立即更新") {
                        Task { await store.refresh() }
                    }
                    .disabled(store.isLoading)
                }

                Section {
                    TextField("資料網址", text: $baseURL, axis: .vertical)
                        .font(.footnote.monospaced())
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    HStack {
                        Button("儲存並重新下載") {
                            store.baseURLString = baseURL
                            baseURL = store.baseURLString
                            Task { await store.refresh() }
                        }
                        Spacer()
                        Button("還原預設") {
                            store.baseURLString = ""
                            baseURL = store.baseURLString
                            Task { await store.refresh() }
                        }
                    }
                } header: {
                    Text("資料來源")
                } footer: {
                    Text("預設讀取 GitHub repo 裡由每日批次產生的 JSON。改用 Cloudflare Pages 時，填入其網址的 data 資料夾。")
                }

                Section("免責聲明") {
                    Text(Disclaimer.text).font(.footnote).foregroundStyle(.secondary)
                }

                Section("關於") {
                    LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                    Link("GitHub：james101511/lowtide", destination: URL(string: "https://github.com/james101511/lowtide")!)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("設定")
            .onAppear { baseURL = store.baseURLString }
        }
    }
}
