import SwiftUI

/// 用于 sheet(item:) 的页面索引包装（Int 本身不遵循 Identifiable）
struct PageSelection: Identifiable {
    let id: Int
}

enum AppTheme {
    static let primary = Color(red: 0.11, green: 0.36, blue: 0.72)
    static let primarySoft = Color(red: 0.92, green: 0.95, blue: 0.99)
    static let background = Color(red: 0.96, green: 0.97, blue: 0.99)
    static let card = Color.white
    static let textPrimary = Color(red: 0.13, green: 0.15, blue: 0.19)
    static let textSecondary = Color(red: 0.42, green: 0.46, blue: 0.52)
    static let border = Color(red: 0.87, green: 0.89, blue: 0.93)
    static let danger = Color(red: 0.82, green: 0.23, blue: 0.22)
    static let success = Color(red: 0.13, green: 0.58, blue: 0.35)
    static let cornerRadius: CGFloat = 14
}

struct PrimaryButtonStyle: ButtonStyle {
    var disabled: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(disabled ? Color.gray.opacity(0.4) : AppTheme.primary)
            .cornerRadius(11)
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(AppTheme.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(AppTheme.primarySoft)
            .cornerRadius(11)
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct DestructiveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(AppTheme.danger)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(AppTheme.danger.opacity(0.1))
            .cornerRadius(11)
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 42))
                .foregroundColor(AppTheme.primary.opacity(0.5))
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(AppTheme.textPrimary)
            Text(message)
                .font(.system(size: 14))
                .foregroundColor(AppTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }
}

struct ProcessingOverlay: View {
    let title: String
    let progress: Double?
    let cancel: (() -> Void)?

    var body: some View {
        ZStack {
            Color.black.opacity(0.38).edgesIgnoringSafeArea(.all)
            VStack(spacing: 16) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: AppTheme.primary))
                    .scaleEffect(1.3)
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(AppTheme.textPrimary)
                if let progress = progress {
                    ProgressView(value: progress)
                        .progressViewStyle(LinearProgressViewStyle(tint: AppTheme.primary))
                        .frame(width: 220)
                    Text("\(Int(progress * 100))%")
                        .font(.system(size: 13))
                        .foregroundColor(AppTheme.textSecondary)
                }
                if let cancel = cancel {
                    Button("取消", action: cancel)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(AppTheme.textSecondary)
                        .padding(.top, 4)
                }
            }
            .padding(28)
            .frame(width: 280)
            .background(AppTheme.card)
            .cornerRadius(16)
            .shadow(radius: 20)
        }
    }
}

enum FormatHelper {
    static func fileSize(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }

    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func defaultDocumentTitle(prefix: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmm"
        return "\(prefix)_\(formatter.string(from: Date()))"
    }
}
