import Foundation

enum FinMindError: Error, CustomStringConvertible {
    /// 額度用完或被拒：本次批次停止繼續呼叫 FinMind。
    case quota(String)
    case api(String)

    var description: String {
        switch self {
        case let .quota(message): return "FinMind 額度不足或被拒：\(message)"
        case let .api(message): return "FinMind 錯誤：\(message)"
        }
    }
}

struct FinMindClient {
    var token: String?
    /// 每次呼叫之間的間隔，避免短時間大量請求。
    var delay: TimeInterval

    private static let base = "https://api.finmindtrade.com/api/v4/data"

    struct Response<Row: Decodable>: Decodable {
        var msg: String?
        var status: Int?
        var data: [Row]?
    }

    struct InfoRow: Decodable {
        var stock_id: String
        var stock_name: String
        var industry_category: String?
        var type: String?
    }

    struct RatioRow: Decodable {
        var date: String
        var PER: Double?
        var PBR: Double?
        var dividend_yield: Double?
    }

    struct PriceRow: Decodable {
        var date: String
        var close: Double
    }

    struct StatementRow: Decodable {
        var date: String
        var type: String
        var value: Double?
    }

    struct DividendRow: Decodable {
        var date: String
        var CashEarningsDistribution: Double?
        var CashStatutorySurplus: Double?
        var StockEarningsDistribution: Double?
        var StockStatutorySurplus: Double?
        var CashExDividendTradingDate: String?
        var StockExDividendTradingDate: String?
    }

    func info() async throws -> [InfoRow] {
        try await request("TaiwanStockInfo", stockID: nil, start: nil)
    }

    func ratios(_ code: String, since start: String) async throws -> [RatioRow] {
        try await request("TaiwanStockPER", stockID: code, start: start)
    }

    func statements(_ code: String, since start: String) async throws -> [StatementRow] {
        try await request("TaiwanStockFinancialStatements", stockID: code, start: start)
    }

    func prices(_ code: String, since start: String) async throws -> [PriceRow] {
        try await request("TaiwanStockPrice", stockID: code, start: start)
    }

    func dividends(_ code: String, since start: String) async throws -> [DividendRow] {
        try await request("TaiwanStockDividend", stockID: code, start: start)
    }

    private func request<Row: Decodable>(_ dataset: String, stockID: String?, start: String?) async throws -> [Row] {
        var components = URLComponents(string: Self.base)!
        var items = [URLQueryItem(name: "dataset", value: dataset)]
        if let stockID { items.append(URLQueryItem(name: "data_id", value: stockID)) }
        if let start { items.append(URLQueryItem(name: "start_date", value: start)) }
        if let token, !token.isEmpty { items.append(URLQueryItem(name: "token", value: token)) }
        components.queryItems = items

        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }

        let data: Data
        do {
            data = try await HTTP.get(components.url!)
        } catch let HTTPError.status(code, _) where [402, 403, 429].contains(code) {
            // 遇到額度或封鎖相關錯誤就停止，不重試，避免被封 IP。
            throw FinMindError.quota("HTTP \(code)")
        }

        let response = try JSONDecoder().decode(Response<Row>.self, from: data)
        if let status = response.status, status != 200 {
            let message = response.msg ?? "status \(status)"
            if [402, 403, 429].contains(status) { throw FinMindError.quota(message) }
            throw FinMindError.api(message)
        }
        return response.data ?? []
    }
}
