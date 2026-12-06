import Foundation

/// 用上市股票的本益比、本淨比與市值，組出「成分股加權」的本益比與本淨比，給大盤型 ETF 估值。
///
/// - 台灣 50：上市市值前 50 名
/// - 中型 100：上市市值第 51–150 名
/// - 加權：全部上市股票
///
/// 加權方式與指數公司相同：本益比 = 總市值 ÷ 總盈餘、本淨比 = 總市值 ÷ 總淨值。
/// 股數用目前的已發行股數（歷史股數變化不大，誤差可接受）。
enum IndexBuilder {
    enum Benchmark: String, CaseIterable {
        case taiwan50 = "台灣 50 成分股"
        case midCap100 = "中型 100 成分股"
        case taiex = "上市股票加權"

        var ranks: Range<Int>? {
            switch self {
            case .taiwan50: return 0..<50
            case .midCap100: return 50..<150
            case .taiex: return nil
            }
        }

        /// 依 ETF 名稱判斷追蹤的指數；槓桿、反向 ETF 不適用。
        static func match(code: String, name: String) -> Benchmark? {
            if code.hasSuffix("L") || code.hasSuffix("R") || name.contains("正2") || name.contains("反1") { return nil }
            let normalized = name.replacingOccurrences(of: "臺", with: "台")
            if normalized.contains("台灣50") || normalized.contains("台50") { return .taiwan50 }
            if normalized.contains("中型100") { return .midCap100 }
            if normalized.contains("台灣加權") { return .taiex }
            return nil
        }
    }

    struct Point {
        var per: Double?
        var pbr: Double?
    }

    /// 某一天的成分股加權本益比、本淨比。`points` 是該日上市股票的倍數，`closes` 是收盤價。
    static func compute(
        _ benchmark: Benchmark,
        ratios: [String: OfficialHistory.RatioPoint],
        closes: [String: Double],
        shares: [String: Double]
    ) -> Point {
        let caps: [(code: String, cap: Double)] = ratios.keys.compactMap { code in
            guard let count = shares[code], let close = closes[code], close > 0 else { return nil }
            return (code, close * count)
        }
        .sorted { $0.cap > $1.cap }

        let members: ArraySlice<(code: String, cap: Double)>
        if let ranks = benchmark.ranks {
            guard caps.count >= ranks.upperBound else { return Point(per: nil, pbr: nil) }
            members = caps[ranks]
        } else {
            members = caps[...]
        }

        var totalCap = 0.0, earnings = 0.0, capWithEarnings = 0.0, equity = 0.0, capWithEquity = 0.0
        for member in members {
            totalCap += member.cap
            if let per = ratios[member.code]?.per, per > 0 {
                earnings += member.cap / per
                capWithEarnings += member.cap
            }
            if let pbr = ratios[member.code]?.pbr, pbr > 0 {
                equity += member.cap / pbr
                capWithEquity += member.cap
            }
        }
        // 虧損公司不納入本益比計算（與一般指數本益比做法相同）。
        return Point(
            per: earnings > 0 ? capWithEarnings / earnings : nil,
            pbr: equity > 0 ? capWithEquity / equity : nil
        )
    }
}
