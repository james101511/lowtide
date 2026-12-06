import Foundation
import LowtideCore

/// 證交所、櫃買中心當日收盤資料。
struct DailyQuote {
    var code: String
    var name: String
    var market: Market
    var close: Double
    var change: Double
    var volume: Double
    /// yyyy-MM-dd
    var date: String

    var kind: SecurityKind { code.hasPrefix("00") ? .etf : .stock }
}

/// 當日本益比、本淨比、殖利率。
struct DailyRatio {
    var per: Double?
    var pbr: Double?
    var dividendYield: Double?
    /// 每股現金股利（櫃買中心提供；證交所沒有）。
    var dividendPerShare: Double?
}

enum OfficialSources {
    static let twseQuotes = URL(string: "https://openapi.twse.com.tw/v1/exchangeReport/STOCK_DAY_ALL")!
    static let twseRatios = URL(string: "https://openapi.twse.com.tw/v1/exchangeReport/BWIBBU_ALL")!
    static let tpexQuotes = URL(string: "https://www.tpex.org.tw/openapi/v1/tpex_mainboard_daily_close_quotes")!
    static let tpexRatios = URL(string: "https://www.tpex.org.tw/openapi/v1/tpex_mainboard_peratio_analysis")!

    /// 普通股：4 位數字、不以 0 開頭。ETF：00 開頭，可帶一個英文字尾（例如 00679B、00631L）。
    static func isTracked(_ code: String) -> Bool {
        code.range(of: #"^[1-9][0-9]{3}$"#, options: .regularExpression) != nil
            || code.range(of: #"^00[0-9]{2,4}[A-Z]?$"#, options: .regularExpression) != nil
    }

    static func fetchQuotes() async throws -> [DailyQuote] {
        async let twse = rows(twseQuotes)
        async let tpex = rows(tpexQuotes)

        var quotes: [DailyQuote] = []
        for row in try await twse {
            guard let code = row["Code"], isTracked(code),
                  let close = number(row["ClosingPrice"]), close > 0,
                  let date = rocDate(row["Date"]) else { continue }
            quotes.append(DailyQuote(
                code: code, name: row["Name"] ?? code, market: .twse, close: close,
                change: number(row["Change"]) ?? 0, volume: number(row["TradeVolume"]) ?? 0, date: date
            ))
        }
        for row in try await tpex {
            guard let code = row["SecuritiesCompanyCode"], isTracked(code),
                  let close = number(row["Close"]), close > 0,
                  let date = rocDate(row["Date"]) else { continue }
            quotes.append(DailyQuote(
                code: code, name: row["CompanyName"] ?? code, market: .tpex, close: close,
                change: number(row["Change"]) ?? 0, volume: number(row["TradingShares"]) ?? 0, date: date
            ))
        }
        return quotes
    }

    static func fetchRatios() async throws -> [String: DailyRatio] {
        async let twse = rows(twseRatios)
        async let tpex = rows(tpexRatios)

        var ratios: [String: DailyRatio] = [:]
        for row in try await twse {
            guard let code = row["Code"] else { continue }
            ratios[code] = DailyRatio(
                per: number(row["PEratio"]), pbr: number(row["PBratio"]), dividendYield: number(row["DividendYield"])
            )
        }
        for row in try await tpex {
            guard let code = row["SecuritiesCompanyCode"] else { continue }
            ratios[code] = DailyRatio(
                per: number(row["PriceEarningRatio"]), pbr: number(row["PriceBookRatio"]), dividendYield: number(row["YieldRatio"]),
                dividendPerShare: number(row["DividendPerShare"]).flatMap { $0 > 0 ? $0 : nil }
            )
        }
        return ratios
    }

    static let twseCompanies = URL(string: "https://openapi.twse.com.tw/v1/opendata/t187ap03_L")!

    /// 上市公司已發行普通股數，用來算市值、組出台灣 50 等成分股。
    static func fetchShares() async throws -> [String: Double] {
        var shares: [String: Double] = [:]
        for row in try await rows(twseCompanies) {
            guard let code = row["公司代號"], let count = number(row["已發行普通股數或TDR原股發行股數"]), count > 0 else { continue }
            shares[code] = count
        }
        return shares
    }

    private static func rows(_ url: URL) async throws -> [[String: String]] {
        let data = try await HTTP.get(url, retries: 2)
        return try JSONDecoder().decode([[String: String]].self, from: data)
    }

    /// "1,234.5"、" -0.10 "、"+0.5" → Double；"--"、"" → nil。
    static func number(_ text: String?) -> Double? {
        guard let text else { return nil }
        let cleaned = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else { return nil }
        return value
    }

    /// 民國日期 "1151204" → "2026-12-04"。
    static func rocDate(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), text.count == 7,
              let rocYear = Int(text.prefix(3)) else { return nil }
        let month = text.dropFirst(3).prefix(2)
        let day = text.suffix(2)
        return "\(rocYear + 1911)-\(month)-\(day)"
    }
}
