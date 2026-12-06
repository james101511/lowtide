import Foundation

/// 證交所、櫃買中心「指定日期 / 期間的全市場資料」：一次呼叫就是全市場，用來建立歷史。
///
/// - 本益比、本淨比、殖利率：證交所 BWIBBU_d、櫃買中心 peQryDate（指定日期）
/// - ETF 收盤價：證交所 MI_INDEX（type=0099P）、櫃買中心 dailyQuotes（指定日期）
/// - 除權息：證交所 TWT49U、櫃買中心 exDailyQ（指定期間）
enum OfficialHistory {
    /// 某一天全市場的倍數。
    struct RatioPoint: Codable {
        var per: Double?
        var pbr: Double?
        /// 殖利率（%）
        var yield: Double?
        /// 每股現金股利（最近股利年度）
        var dps: Double?
        /// 收盤價（證交所才有；舊的取樣沒有時，用每股股利 ÷ 殖利率反推）
        var close: Double? = nil

        /// 收盤價；沒有記錄時用每股股利 ÷ 殖利率反推。
        var impliedClose: Double? {
            if let close { return close }
            guard let dps, let yield, yield > 0 else { return nil }
            return dps / yield * 100
        }
    }

    /// 一筆除權息紀錄。
    struct DividendRecord: Codable {
        var code: String
        /// yyyy-MM-dd
        var date: String
        var cash: Double
        var stock: Double
    }

    enum Market: String { case twse, tpex }

    /// 證交所請求之間的間隔：證交所會封鎖太密集的請求。
    static var twseDelay: TimeInterval = 3
    static var tpexDelay: TimeInterval = 1

    // MARK: 本益比、本淨比、殖利率

    /// 非交易日回傳 nil。
    static func twseRatios(on date: String) async throws -> [String: RatioPoint]? {
        let url = URL(string: "https://www.twse.com.tw/exchangeReport/BWIBBU_d?response=json&date=\(compact(date))&selectType=ALL")!
        guard let rows = try await twseRows(url) else { return nil }
        // 證券代號, 證券名稱, 收盤價, 殖利率(%), 股利年度, 本益比, 股價淨值比, 財報年/季
        var result: [String: RatioPoint] = [:]
        for row in rows where row.count >= 7 {
            let close = number(row[2])
            let yield = number(row[3])
            result[text(row[0])] = RatioPoint(
                per: positive(number(row[5])),
                pbr: positive(number(row[6])),
                yield: positive(yield),
                dps: positive(yield.flatMap { y in close.map { y * $0 / 100 } }),
                close: positive(close)
            )
        }
        return result
    }

    static func tpexRatios(on date: String) async throws -> [String: RatioPoint]? {
        let url = URL(string: "https://www.tpex.org.tw/www/zh-tw/afterTrading/peQryDate?date=\(slashed(date))&response=json")!
        guard let rows = try await tpexRows(url) else { return nil }
        // 股票代號, 公司名稱, 本益比, 每股股利, 股利年度, 殖利率(%), 股價淨值比
        var result: [String: RatioPoint] = [:]
        for row in rows where row.count >= 7 {
            result[text(row[0])] = RatioPoint(
                per: positive(number(row[2])),
                pbr: positive(number(row[6])),
                yield: positive(number(row[5])),
                dps: positive(number(row[3]))
            )
        }
        return result
    }

    // MARK: ETF 收盤價

    static func twseETFCloses(on date: String) async throws -> [String: Double]? {
        let url = URL(string: "https://www.twse.com.tw/exchangeReport/MI_INDEX?response=json&date=\(compact(date))&type=0099P")!
        try await pause(.twse)
        let object = try await json(url)
        guard text(object["stat"]).uppercased() == "OK", let tables = object["tables"] as? [[String: Any]] else { return nil }
        var result: [String: Double] = [:]
        for table in tables {
            guard let fields = table["fields"] as? [String],
                  let codeIndex = fields.firstIndex(of: "證券代號"),
                  let closeIndex = fields.firstIndex(of: "收盤價"),
                  let rows = table["data"] as? [[Any]] else { continue }
            for row in rows where row.count > closeIndex {
                if let close = positive(number(row[closeIndex])) { result[text(row[codeIndex])] = close }
            }
        }
        return result.isEmpty ? nil : result
    }

    static func tpexETFCloses(on date: String) async throws -> [String: Double]? {
        let url = URL(string: "https://www.tpex.org.tw/www/zh-tw/afterTrading/dailyQuotes?date=\(slashed(date))&response=json")!
        guard let rows = try await tpexRows(url) else { return nil }
        // 代號, 名稱, 收盤, ...
        var result: [String: Double] = [:]
        for row in rows where row.count >= 3 {
            let code = text(row[0])
            guard code.hasPrefix("00"), let close = positive(number(row[2])) else { continue }
            result[code] = close
        }
        return result
    }

    // MARK: 除權息

    static func twseDividends(year: Int) async throws -> [DividendRecord] {
        let url = URL(string: "https://www.twse.com.tw/exchangeReport/TWT49U?response=json&startDate=\(year)0101&endDate=\(year)1231")!
        guard let rows = try await twseRows(url) else { return [] }
        // 資料日期, 股票代號, 名稱, 除權息前收盤價, 除權息參考價, 權值+息值, 權/息, ...
        // 「權息」同時配股配息，這份資料沒有拆開，整筆算現金股利（只影響顯示，股票的股利法用官方殖利率）。
        return rows.compactMap { row in
            guard row.count >= 7, let date = rocDate(text(row[0])), let value = positive(number(row[5])) else { return nil }
            let kind = text(row[6])
            return DividendRecord(
                code: text(row[1]), date: date,
                cash: kind == "權" ? 0 : value,
                stock: kind == "權" ? value : 0
            )
        }
    }

    static func tpexDividends(year: Int) async throws -> [DividendRecord] {
        let url = URL(string: "https://www.tpex.org.tw/www/zh-tw/bulletin/exDailyQ?startDate=\(year)%2F01%2F01&endDate=\(year)%2F12%2F31&response=json")!
        guard let rows = try await tpexRows(url) else { return [] }
        // 除權息日期, 代號, 名稱, 除權息前收盤價, 除權息參考價, 權值, 息值, ...
        return rows.compactMap { row in
            guard row.count >= 7, let date = rocDate(text(row[0])) else { return nil }
            let stock = number(row[5]) ?? 0
            let cash = number(row[6]) ?? 0
            guard cash > 0 || stock > 0 else { return nil }
            return DividendRecord(code: text(row[1]), date: date, cash: cash, stock: stock)
        }
    }

    // MARK: 共用

    private static func twseRows(_ url: URL) async throws -> [[Any]]? {
        try await pause(.twse)
        let object = try await json(url)
        guard text(object["stat"]).uppercased() == "OK" else { return nil }
        if let data = object["data"] as? [[Any]] { return data }
        if let tables = object["tables"] as? [[String: Any]], let data = tables.first?["data"] as? [[Any]] { return data }
        return nil
    }

    private static func tpexRows(_ url: URL) async throws -> [[Any]]? {
        try await pause(.tpex)
        let object = try await json(url)
        guard let tables = object["tables"] as? [[String: Any]],
              let data = tables.first?["data"] as? [[Any]], !data.isEmpty else { return nil }
        return data
    }

    private static func json(_ url: URL) async throws -> [String: Any] {
        let data = try await HTTP.get(url, retries: 2)
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return object as? [String: Any] ?? [:]
    }

    private static func pause(_ market: Market) async throws {
        let seconds = market == .twse ? twseDelay : tpexDelay
        if seconds > 0 { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    }

    static func text(_ value: Any?) -> String {
        switch value {
        case let string as String: return string.trimmingCharacters(in: .whitespacesAndNewlines)
        case let number as NSNumber: return number.stringValue
        default: return ""
        }
    }

    static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        return OfficialSources.number(text(value))
    }

    static func positive(_ value: Double?) -> Double? {
        guard let value, value > 0, value.isFinite else { return nil }
        return value
    }

    /// "114年01月02日"、"114/01/10" → "2025-01-02"
    static func rocDate(_ text: String) -> String? {
        let digits = text.split(whereSeparator: { !$0.isNumber }).map(String.init)
        guard digits.count == 3, let year = Int(digits[0]), let month = Int(digits[1]), let day = Int(digits[2]) else { return nil }
        func pad(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return "\(year + 1911)-\(pad(month))-\(pad(day))"
    }

    /// "2025-01-02" → "20250102"
    static func compact(_ date: String) -> String { date.replacingOccurrences(of: "-", with: "") }

    /// "2025-01-02" → "2025%2F01%2F02"
    static func slashed(_ date: String) -> String { date.replacingOccurrences(of: "-", with: "%2F") }
}
