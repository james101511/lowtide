import Foundation
import LowtideCore

/// 全市場月營收（官方）：
/// - 最新月份：證交所 `t187ap05_L`、櫃買中心 `mopsfin_t187ap05_O`（OpenAPI，一次就是全市場）
/// - 過去月份：公開資訊觀測站的月營收彙總表靜態頁（`t21sc03_<民國年>_<月>_0.html`），一個市場一個月一次呼叫
///
/// 金額單位都是千元。
enum OfficialRevenue {
    struct Point: Equatable {
        /// 當月營收（千元）
        var revenue: Double
        /// 去年當月營收（千元）
        var lastYear: Double?
    }

    static let twseLatest = URL(string: "https://openapi.twse.com.tw/v1/opendata/t187ap05_L")!
    static let tpexLatest = URL(string: "https://www.tpex.org.tw/openapi/v1/mopsfin_t187ap05_O")!

    /// 最新一期月營收：`[yyyy-MM: [代號: Point]]`。
    static func latest() async throws -> [String: [String: Point]] {
        async let twse = rows(twseLatest)
        async let tpex = rows(tpexLatest)
        var result: [String: [String: Point]] = [:]
        for row in try await twse + tpex {
            guard let code = row["公司代號"], OfficialSources.isTracked(code),
                  let month = rocMonth(row["資料年月"]),
                  let revenue = OfficialSources.number(row["營業收入-當月營收"]) else { continue }
            result[month, default: [:]][code] = Point(
                revenue: revenue,
                lastYear: OfficialSources.number(row["營業收入-去年當月營收"])
            )
        }
        return result
    }

    enum Market: String { case sii, otc }

    /// 公開資訊觀測站某月的月營收彙總表；查不到（例如還沒公布）回傳 nil。
    static func month(_ month: String, market: Market) async throws -> [String: Point]? {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        let url = URL(string: "https://mopsov.twse.com.tw/nas/t21/\(market.rawValue)/t21sc03_\(parts[0] - 1911)_\(parts[1])_0.html")!
        let data: Data
        do {
            data = try await HTTP.get(url, retries: 2)
        } catch HTTPError.status(404, _) {
            return nil
        }
        let points = parse(data)
        return points.isEmpty ? nil : points
    }

    /// 解析彙總表：每列「代號、名稱、當月營收、上月營收、去年當月營收、…」。
    /// 網頁是 Big5，但只需要 ASCII 的代號與數字，所以用 Latin-1 讀，中文名稱不解析。
    static func parse(_ data: Data) -> [String: Point] {
        guard let html = String(data: data, encoding: .isoLatin1) else { return [:] }
        let rowPattern = try! NSRegularExpression(pattern: "<tr align=right>(.*?)</tr>", options: [.caseInsensitive, .dotMatchesLineSeparators])
        let cellPattern = try! NSRegularExpression(pattern: "<t[dh][^>]*>(.*?)</t[dh]>", options: [.caseInsensitive, .dotMatchesLineSeparators])
        let tagPattern = try! NSRegularExpression(pattern: "<[^>]+>")
        let text = html as NSString

        var result: [String: Point] = [:]
        for row in rowPattern.matches(in: html, range: NSRange(location: 0, length: text.length)) {
            let rowText = text.substring(with: row.range(at: 1)) as NSString
            let cells = cellPattern.matches(in: rowText as String, range: NSRange(location: 0, length: rowText.length)).map { match -> String in
                let raw = rowText.substring(with: match.range(at: 1))
                return tagPattern
                    .stringByReplacingMatches(in: raw, range: NSRange(location: 0, length: (raw as NSString).length), withTemplate: "")
                    .replacingOccurrences(of: "&nbsp;", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard cells.count >= 5, cells[0].range(of: #"^[1-9][0-9]{3}$"#, options: .regularExpression) != nil,
                  let revenue = OfficialSources.number(cells[2]) else { continue }
            result[cells[0]] = Point(revenue: revenue, lastYear: OfficialSources.number(cells[4]))
        }
        return result
    }

    /// 民國年月 "11510" → "2026-10"。
    static func rocMonth(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), text.count == 5,
              let year = Int(text.prefix(3)), let month = Int(text.suffix(2)), (1...12).contains(month) else { return nil }
        return "\(year + 1911)-\(month < 10 ? "0" : "")\(month)"
    }

    private static func rows(_ url: URL) async throws -> [[String: String]] {
        let data = try await HTTP.get(url, retries: 2)
        return try JSONDecoder().decode([[String: String]].self, from: data)
    }
}
