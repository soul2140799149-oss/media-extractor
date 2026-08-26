import SwiftUI

enum AppTheme {
    static let brandGreen = Color(red: 0.17, green: 0.61, blue: 0.34)
    static let secondaryGreen = Color(red: 0.91, green: 0.97, blue: 0.93)
    static let pageBackground = Color(uiColor: .systemGroupedBackground)
    static let cardBackground = Color(uiColor: .systemBackground)
    static let insetBackground = Color(uiColor: .secondarySystemGroupedBackground)
    static let primaryText = Color(uiColor: .label)
    static let secondaryText = Color(uiColor: .secondaryLabel)
    static let cardRadius: CGFloat = 26
    static let insetRadius: CGFloat = 18
}

private struct AppCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(20)
            .background(AppTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
            .shadow(color: Color.black.opacity(0.045), radius: 12, x: 0, y: 4)
    }
}

extension View {
    func appCard() -> some View {
        modifier(AppCardModifier())
    }
}

enum AppActionButtonKind {
    case primary
    case secondary
    case neutral
}

struct AppActionButtonStyle: ButtonStyle {
    let kind: AppActionButtonKind
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .foregroundStyle(foregroundColor)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 52)
            .padding(.horizontal, 12)
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
    }

    private var foregroundColor: Color {
        switch kind {
        case .primary: .white
        case .secondary, .neutral: AppTheme.primaryText
        }
    }

    private var backgroundColor: Color {
        switch kind {
        case .primary: AppTheme.brandGreen
        case .secondary: AppTheme.secondaryGreen
        case .neutral: AppTheme.insetBackground
        }
    }
}

struct StatusTile: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryText)
            Text(value)
                .font(.headline.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(15)
        .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
        .background(AppTheme.insetBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.insetRadius, style: .continuous))
    }
}

struct ToastView: View {
    let message: String

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(AppTheme.brandGreen)
            Text(message)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial)
        .clipShape(Capsule())
        .shadow(color: Color.black.opacity(0.12), radius: 10, x: 0, y: 4)
    }
}
