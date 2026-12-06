import Foundation

/// App 與每日批次共用的 JSON 設定與檔案路徑。
public enum LowtideJSON {
    public static let snapshotFile = "stocks.json"
    public static let metaFile = "meta.json"
    public static let detailDirectory = "stocks"

    public static func detailPath(for code: String) -> String {
        "\(detailDirectory)/\(code).json"
    }

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        JSONDecoder()
    }
}
