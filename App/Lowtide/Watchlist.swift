import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// 自選股：存在本機 UserDefaults。尚未加入 Apple 開發者計畫前，用匯出 / 匯入 JSON 在 iPhone 與 Mac 之間搬移。
@MainActor
@Observable
final class Watchlist {
    private static let key = "watchlist"
    private static let recentKey = "recentCodes"

    private(set) var codes: [String]
    private(set) var recent: [String]

    init() {
        codes = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        recent = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
    }

    func contains(_ code: String) -> Bool { codes.contains(code) }

    func toggle(_ code: String) {
        if let index = codes.firstIndex(of: code) {
            codes.remove(at: index)
        } else {
            codes.append(code)
        }
        save()
    }

    func remove(atOffsets offsets: IndexSet) {
        codes.remove(atOffsets: offsets)
        save()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        codes.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// 匯入時合併：保留現有順序，新代號接在後面。
    func merge(_ imported: [String]) {
        for code in imported where !codes.contains(code) {
            codes.append(code)
        }
        save()
    }

    /// 最近看過的 10 檔。
    func recordVisit(_ code: String) {
        recent.removeAll { $0 == code }
        recent.insert(code, at: 0)
        recent = Array(recent.prefix(10))
        UserDefaults.standard.set(recent, forKey: Self.recentKey)
    }

    func clearRecent() {
        recent = []
        UserDefaults.standard.set(recent, forKey: Self.recentKey)
    }

    private func save() {
        UserDefaults.standard.set(codes, forKey: Self.key)
    }
}

/// 匯出 / 匯入用的檔案格式。
struct WatchlistDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    struct Payload: Codable {
        var app = "Lowtide"
        var version = 1
        var codes: [String]
    }

    var codes: [String]

    init(codes: [String]) {
        self.codes = codes
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        codes = try JSONDecoder().decode(Payload.self, from: data).codes
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        return FileWrapper(regularFileWithContents: try encoder.encode(Payload(codes: codes)))
    }
}
