import SwiftUI
import LowtideCore

/// 設計系統：潮汐藍綠為主色，卡片式版面，數字用圓體。
enum Theme {
    static let accent = Color(red: 0.04, green: 0.47, blue: 0.56)
    static let accentDeep = Color(red: 0.02, green: 0.27, blue: 0.40)

    static let corner: CGFloat = 18
    static let spacing: CGFloat = 16
    static let pagePadding: CGFloat = 16

    static var background: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    static var card: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    static var subtleFill: Color { Color.primary.opacity(0.05) }

    /// 漲紅跌綠（台股慣例）。
    static let up = Color(red: 0.90, green: 0.22, blue: 0.27)
    static let down = Color(red: 0.13, green: 0.62, blue: 0.40)

    static func change(_ value: Double) -> Color {
        if value > 0 { return up }
        if value < 0 { return down }
        return .secondary
    }
}

extension ValuationLabel {
    var color: Color {
        switch self {
        case .cheap: return Color(red: 0.16, green: 0.47, blue: 0.95)
        case .fairLow: return Color(red: 0.10, green: 0.66, blue: 0.62)
        case .fairHigh: return Color(red: 0.96, green: 0.60, blue: 0.16)
        case .expensive: return Color(red: 0.91, green: 0.30, blue: 0.36)
        case .divergent: return Color(red: 0.50, green: 0.48, blue: 0.62)
        }
    }

    var symbol: String {
        switch self {
        case .cheap: return "arrow.down.circle.fill"
        case .fairLow: return "minus.circle.fill"
        case .fairHigh: return "arrow.up.right.circle.fill"
        case .expensive: return "arrow.up.circle.fill"
        case .divergent: return "questionmark.circle.fill"
        }
    }
}

// MARK: - 卡片

struct CardModifier: ViewModifier {
    var padding: CGFloat = Theme.spacing

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06))
            )
    }
}

extension View {
    func card(padding: CGFloat = Theme.spacing) -> some View {
        modifier(CardModifier(padding: padding))
    }

    /// 頁面底色與最大寬度，讓 Mac 寬視窗也不會拉得太開。
    func page() -> some View {
        frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .background(Theme.background)
    }
}

/// 卡片之間的區段標題。
struct SectionTitle<Trailing: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.bold))
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
    }
}
