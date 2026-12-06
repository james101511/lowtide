import SwiftUI
import LowtideCore

// MARK: - 格式化

enum Format {
    static func price(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(value >= 1000 ? 0 : 2)))
    }

    static func number(_ value: Double?, digits: Int = 2) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(digits)))
    }

    static func percent(_ value: Double?, digits: Int = 1) -> String {
        guard let value else { return "—" }
        return value.formatted(.percent.precision(.fractionLength(digits)))
    }

    /// 已經是百分比數字（例如殖利率 5.2 代表 5.2%）。
    static func percentNumber(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(value.formatted(.number.precision(.fractionLength(2))))%"
    }

    static func change(_ value: Double) -> String {
        let sign = value > 0 ? "+" : ""
        return sign + value.formatted(.number.precision(.fractionLength(2)))
    }

    static func changePercent(_ change: Double, close: Double) -> String {
        let previous = close - change
        guard previous > 0 else { return "" }
        let ratio = change / previous
        let sign = ratio > 0 ? "+" : ""
        return sign + ratio.formatted(.percent.precision(.fractionLength(2)))
    }

    /// 成交股數 → 張（1 張 = 1,000 股）。
    static func lots(_ shares: Double) -> String {
        (shares / 1000).formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }

    /// 折價率的短句：「低於合理 12%」或「高於合理 8%」；估值分歧時說明差距。
    static func discount(_ valuation: Valuation?) -> String? {
        guard let valuation else { return nil }
        if !valuation.isConclusive {
            return "方法差 \(number(valuation.spread, digits: 1)) 倍"
        }
        return discount(valuation.discount)
    }

    static func discount(_ value: Double?) -> String? {
        guard let value else { return nil }
        return value >= 0
            ? "低於合理 \(percent(value, digits: 0))"
            : "高於合理 \(percent(-value, digits: 0))"
    }
}

// MARK: - 小元件

/// 估值標籤膠囊。
struct LabelBadge: View {
    var label: ValuationLabel?
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            if !compact, let label { Image(systemName: label.symbol).font(.caption2) }
            Text(label?.title ?? "無估值")
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .foregroundStyle(label?.color ?? .secondary)
        .background((label?.color ?? .secondary).opacity(0.13), in: Capsule())
    }
}

/// 漲跌膠囊：紅底漲、綠底跌。
struct ChangePill: View {
    var change: Double
    var close: Double
    var showPercent = true

    var body: some View {
        Text(showPercent ? "\(Format.change(change))  \(Format.changePercent(change, close: close))" : Format.change(change))
            .font(.caption.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(Theme.change(change))
            .background(Theme.change(change).opacity(0.12), in: Capsule())
    }
}

/// 圓形代號頭像，顏色依估值標籤。
struct StockAvatar: View {
    var stock: StockSummary
    var size: CGFloat = 42

    var body: some View {
        let tint = stock.valuation?.label.color ?? .gray
        ZStack {
            Circle().fill(tint.opacity(0.15))
            Text(String(stock.name.prefix(1)))
                .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
    }
}

struct KindBadge: View {
    var kind: SecurityKind

    var body: some View {
        Text(kind.title)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(Theme.accent)
            .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// 一列股票：頭像、名稱、價格、估值。用在卡片裡。
struct StockRow: View {
    var stock: StockSummary

    var body: some View {
        HStack(spacing: 12) {
            StockAvatar(stock: stock)
            VStack(alignment: .leading, spacing: 3) {
                Text(stock.name).font(.body.weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(stock.kind == .etf ? stock.code : [stock.code, stock.industry].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if stock.kind == .etf { KindBadge(kind: .etf) }
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Text(Format.price(stock.close)).font(.body.weight(.semibold).monospacedDigit())
                Text(Format.change(stock.change))
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(Theme.change(stock.change))
            }
            VStack(alignment: .trailing, spacing: 4) {
                LabelBadge(label: stock.valuation?.label, compact: true)
                if let warning = stock.valuation?.allWarnings.first {
                    Label(warning.kind.title, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                        .labelStyle(.titleAndIcon)
                } else {
                    Text(Format.discount(stock.valuation) ?? " ")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 84, alignment: .trailing)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// 一組股票列，放在同一張卡片裡，中間有分隔線。
struct StockListCard: View {
    var stocks: [StockSummary]
    var emptyText = "沒有符合的股票"

    var body: some View {
        VStack(spacing: 0) {
            if stocks.isEmpty {
                Text(emptyText)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            }
            ForEach(Array(stocks.enumerated()), id: \.element.code) { index, stock in
                NavigationLink(value: stock.code) {
                    StockRow(stock: stock)
                }
                .buttonStyle(.plain)
                if index < stocks.count - 1 {
                    Divider().padding(.leading, 54)
                }
            }
        }
        .card(padding: 14)
    }
}

/// 一個數字小方塊。
struct MetricTile: View {
    var title: String
    var value: String
    var symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }
}

/// 估值軌道：四段顏色，現價以圓點與氣泡標示。
struct ValuationGauge: View {
    var band: ValuationBand
    var price: Double

    private var lower: Double { min(band.cheap * 0.75, price * 0.92) }
    private var upper: Double { max(band.expensive * 1.15, price * 1.08) }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geo in
                let width = geo.size.width
                let x = { (value: Double) -> CGFloat in
                    CGFloat((value - lower) / (upper - lower)) * width
                }
                let marker = min(max(x(price), 8), width - 8)
                ZStack(alignment: .topLeading) {
                    HStack(spacing: 3) {
                        segment(.cheap, x(band.cheap) - x(lower))
                        segment(.fairLow, x(band.fair) - x(band.cheap))
                        segment(.fairHigh, x(band.expensive) - x(band.fair))
                        segment(.expensive, x(upper) - x(band.expensive))
                    }
                    .frame(height: 10)
                    .offset(y: 30)

                    Text("現價 \(Format.price(price))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .foregroundStyle(.white)
                        .background(Color.primary.opacity(0.85), in: Capsule())
                        .fixedSize()
                        .position(x: min(max(marker, 50), width - 50), y: 11)

                    Circle()
                        .fill(Color.primary)
                        .overlay(Circle().stroke(Theme.card, lineWidth: 3))
                        .frame(width: 16, height: 16)
                        .position(x: marker, y: 35)
                }
            }
            .frame(height: 44)

            HStack {
                tick("便宜", band.cheap, .cheap, alignment: .leading)
                Spacer()
                tick("合理", band.fair, .fairLow, alignment: .center)
                Spacer()
                tick("昂貴", band.expensive, .expensive, alignment: .trailing)
            }
        }
    }

    private func segment(_ label: ValuationLabel, _ width: CGFloat) -> some View {
        Capsule().fill(label.color.opacity(0.85)).frame(width: max(width - 3, 2))
    }

    private func tick(_ title: String, _ value: Double, _ label: ValuationLabel, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(label.color)
            Text(Format.price(value)).font(.headline.monospacedDigit())
        }
    }
}

/// 估值分布條：像資產配置圖，四段依檔數比例。
struct DistributionBar: View {
    var counts: [ValuationLabel: Int]

    var body: some View {
        let total = max(ValuationLabel.zones.reduce(0) { $0 + (counts[$1] ?? 0) }, 1)
        VStack(alignment: .leading, spacing: 12) {
            GeometryReader { geo in
                HStack(spacing: 3) {
                    ForEach(ValuationLabel.allCases, id: \.self) { label in
                        let count = counts[label] ?? 0
                        // 估值分歧的檔數只列在圖例，不畫進價位分布條。
                        if count > 0, label != .divergent {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(label.color)
                                .frame(width: max(geo.size.width * CGFloat(count) / CGFloat(total) - 3, 4))
                        }
                    }
                }
            }
            .frame(height: 12)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                ForEach(ValuationLabel.allCases, id: \.self) { label in
                    HStack(spacing: 6) {
                        Circle().fill(label.color).frame(width: 8, height: 8)
                        Text(label.title).font(.subheadline)
                        Spacer()
                        Text("\(counts[label] ?? 0) 檔")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                }
            }
        }
    }
}

struct DataDateFooter: View {
    var date: String?

    var body: some View {
        Text("資料日期 \(date ?? "—") · 來源：證交所、櫃買中心、FinMind\n僅為公式計算結果，不構成投資建議。")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
    }
}
