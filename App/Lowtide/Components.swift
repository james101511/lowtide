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

    /// 成交股數 → 張（1 張 = 1,000 股）。
    static func lots(_ shares: Double) -> String {
        (shares / 1000).formatted(.number.precision(.fractionLength(0)))
    }
}

// MARK: - 顏色

extension ValuationLabel {
    var color: Color {
        switch self {
        case .cheap: return .blue
        case .fairLow: return .teal
        case .fairHigh: return .orange
        case .expensive: return .red
        }
    }
}

/// 台股慣例：漲紅、跌綠。
func changeColor(_ change: Double) -> Color {
    if change > 0 { return .red }
    if change < 0 { return .green }
    return .secondary
}

// MARK: - 元件

struct LabelBadge: View {
    var label: ValuationLabel?

    var body: some View {
        Text(label?.title ?? "無估值")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(label?.color ?? .secondary)
            .background((label?.color ?? .secondary).opacity(0.14), in: Capsule())
    }
}

struct KindBadge: View {
    var kind: SecurityKind

    var body: some View {
        Text(kind.title)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(.secondary)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary.opacity(0.5)))
    }
}

struct StockRow: View {
    var stock: StockSummary

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(stock.name).font(.body.weight(.medium))
                    if stock.kind == .etf { KindBadge(kind: .etf) }
                }
                Text(stock.code).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(Format.price(stock.close)).font(.body.monospacedDigit())
                Text(Format.change(stock.change))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(changeColor(stock.change))
            }
            VStack(alignment: .trailing, spacing: 3) {
                LabelBadge(label: stock.valuation?.label)
                Text(discountText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 76, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }

    private var discountText: String {
        guard let discount = stock.valuation?.discount else { return " " }
        return discount >= 0 ? "低於合理 \(Format.percent(discount, digits: 0))" : "高於合理 \(Format.percent(-discount, digits: 0))"
    }
}

/// 一條價格軸：便宜 / 合理 / 昂貴三個區段，加上現價位置。
struct ValuationBar: View {
    var band: ValuationBand
    var price: Double

    private var lower: Double { min(band.cheap * 0.75, price * 0.95) }
    private var upper: Double { max(band.expensive * 1.15, price * 1.05) }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let width = geo.size.width
                let x = { (value: Double) in CGFloat((value - lower) / (upper - lower)) * width }
                ZStack(alignment: .leading) {
                    segment(from: lower, to: band.cheap, color: ValuationLabel.cheap.color, x: x)
                    segment(from: band.cheap, to: band.fair, color: ValuationLabel.fairLow.color, x: x)
                    segment(from: band.fair, to: band.expensive, color: ValuationLabel.fairHigh.color, x: x)
                    segment(from: band.expensive, to: upper, color: ValuationLabel.expensive.color, x: x)
                    VStack(spacing: 2) {
                        Text("現價").font(.caption2.weight(.semibold))
                        Rectangle().frame(width: 2, height: 22)
                    }
                    .foregroundStyle(.primary)
                    .position(x: min(max(x(price), 1), width - 1), y: 14)
                }
            }
            .frame(height: 30)

            HStack {
                priceLabel("便宜", band.cheap, .cheap)
                Spacer()
                priceLabel("合理", band.fair, .fairLow)
                Spacer()
                priceLabel("昂貴", band.expensive, .expensive)
            }
        }
    }

    private func segment(from start: Double, to end: Double, color: Color, x: (Double) -> CGFloat) -> some View {
        Rectangle()
            .fill(color.opacity(0.75))
            .frame(width: max(0, x(end) - x(start)), height: 8)
            .offset(x: x(start), y: 10)
    }

    private func priceLabel(_ title: String, _ value: Double, _ label: ValuationLabel) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(label.color)
            Text(Format.price(value)).font(.subheadline.monospacedDigit().weight(.semibold))
        }
    }
}

struct DataDateFooter: View {
    var date: String?

    var body: some View {
        Text("資料日期 \(date ?? "—")・來源：證交所、櫃買中心、FinMind。僅為公式計算結果，不構成投資建議。")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}
