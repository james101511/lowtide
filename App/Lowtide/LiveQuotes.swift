import Foundation
import LowtideCore

/// 證交所盤中行情（mis.twse.com.tw，證交所網站自己在用的 API）：成交價約 5 秒更新一次。
/// 上市、上櫃都有，一次可查多檔。
struct LiveQuote: Equatable {
    var code: String
    /// 最近成交價；還沒成交時用最佳買價或昨收。
    var price: Double
    var previousClose: Double
    /// yyyy-MM-dd
    var date: String
    /// HH:mm
    var time: String
}

enum LiveQuoteClient {
    /// 一次查詢的檔數上限，避免網址太長或被擋。
    static let batchSize = 40

    static func fetch(_ stocks: [StockSummary]) async throws -> [LiveQuote] {
        var result: [LiveQuote] = []
        for start in stride(from: 0, to: stocks.count, by: batchSize) {
            let batch = stocks[start..<min(start + batchSize, stocks.count)]
            let channels = batch
                .map { "\($0.market == .twse ? "tse" : "otc")_\($0.code).tw" }
                .joined(separator: "%7C")
            guard let url = URL(string: "https://mis.twse.com.tw/stock/api/getStockInfo.jsp?ex_ch=\(channels)&json=1&delay=0") else { continue }
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 15
            let (data, _) = try await URLSession.shared.data(for: request)
            result += parse(data)
        }
        return result
    }

    static func parse(_ data: Data) -> [LiveQuote] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["msgArray"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let code = row["c"] as? String,
                  let previous = number(row["y"]), previous > 0,
                  let day = row["d"] as? String, day.count == 8 else { return nil }
            let bid = (row["b"] as? String)?.split(separator: "_").first.flatMap { number(String($0)) }
            let price = number(row["z"]) ?? bid ?? previous
            let time = (row["t"] as? String).map { String($0.prefix(5)) } ?? ""
            let date = "\(day.prefix(4))-\(day.dropFirst(4).prefix(2))-\(day.suffix(2))"
            return LiveQuote(code: code, price: price, previousClose: previous, date: date, time: time)
        }
    }

    /// "2140.0000" → 2140；"-" 或空字串 → nil。
    private static func number(_ value: Any?) -> Double? {
        guard let text = value as? String, let number = Double(text), number > 0 else { return nil }
        return number
    }
}

/// 台股交易時間（台灣時間平日 9:00–13:30，多留幾分鐘等收盤價）。
enum MarketHours {
    static var isOpen: Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei") ?? TimeZone(secondsFromGMT: 8 * 3600)!
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: Date())
        guard let weekday = parts.weekday, (2...6).contains(weekday), let hour = parts.hour, let minute = parts.minute else { return false }
        let minutes = hour * 60 + minute
        return minutes >= 8 * 60 + 55 && minutes <= 13 * 60 + 40
    }
}

extension StockSummary {
    /// 用即時價取代收盤價：價位（便宜 / 合理 / 昂貴價）不變，標籤與折價率依即時價重算。
    func applying(_ quote: LiveQuote) -> StockSummary {
        var copy = self
        copy.close = quote.price
        copy.change = quote.price - quote.previousClose
        // 本益比與殖利率跟著價格變。
        let ratio = close > 0 ? quote.price / close : 1
        copy.per = per.map { $0 * ratio }
        copy.dividendYield = dividendYield.map { $0 / ratio }
        if var valuation = copy.valuation {
            if valuation.isConclusive {
                let relative = ValuationEngine.label(close: quote.price, band: valuation.band)
                let anchored = ValuationEngine.anchoredLabel(relative, kind: kind, per: copy.per, dividendYield: copy.dividendYield)
                valuation.label = anchored.label
                valuation.labelNote = anchored.note
            }
            valuation.discount = (valuation.band.fair - quote.price) / valuation.band.fair
            // 警示只針對「看起來便宜」；價格漲上去就不再適用。
            if valuation.label != .cheap && valuation.label != .fairLow { valuation.warnings = nil }
            copy.valuation = valuation
        }
        return copy
    }
}
