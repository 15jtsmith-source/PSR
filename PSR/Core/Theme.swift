import SwiftUI

/// Visual language for Public Safety Radio: dark navy/black panels, blue signal accents.
enum PSRTheme {
    static let background = Color(red: 0.02, green: 0.03, blue: 0.07)
    static let backgroundTop = Color(red: 0.04, green: 0.07, blue: 0.16)
    static let panel = Color(red: 0.06, green: 0.09, blue: 0.18)
    static let panelRaised = Color(red: 0.09, green: 0.13, blue: 0.25)
    static let stroke = Color(red: 0.18, green: 0.27, blue: 0.48).opacity(0.55)
    static let signal = Color(red: 0.22, green: 0.62, blue: 1.0)
    static let signalBright = Color(red: 0.45, green: 0.80, blue: 1.0)
    static let textPrimary = Color.white
    static let textSecondary = Color(red: 0.62, green: 0.69, blue: 0.82)
    static let ok = Color(red: 0.25, green: 0.85, blue: 0.55)
    static let warn = Color(red: 1.0, green: 0.74, blue: 0.20)
    static let danger = Color(red: 1.0, green: 0.30, blue: 0.30)
    static let transmit = Color(red: 1.0, green: 0.22, blue: 0.22)

    static var backgroundGradient: LinearGradient {
        LinearGradient(colors: [backgroundTop, background], startPoint: .top, endPoint: .bottom)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// Standard card container used across the app.
struct PanelCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(PSRTheme.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(PSRTheme.stroke, lineWidth: 1)
        )
    }
}

/// Section header with optional trailing action.
struct SectionHeader: View {
    let title: String
    var systemImage: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(PSRTheme.signal)
            }
            Text(title.uppercased())
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .tracking(1.2)
                .foregroundStyle(PSRTheme.textSecondary)
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(PSRTheme.signal)
            }
        }
    }
}

/// Animated bar-style signal indicator. `level` is 0...1; nil means "unknown".
struct SignalBars: View {
    var level: Double?
    var active: Bool = true
    var bars: Int = 5

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<bars, id: \.self) { i in
                let threshold = Double(i + 1) / Double(bars)
                let lit = (level ?? 0) >= threshold - 0.001
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(lit && active ? PSRTheme.signal : PSRTheme.stroke)
                    .frame(width: 4, height: CGFloat(5 + i * 3))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: level)
        .accessibilityLabel(level.map { "Signal \(Int($0 * 100)) percent" } ?? "Signal unknown")
    }
}

/// Small pill describing a status.
struct StatusPill: View {
    let text: String
    var color: Color = PSRTheme.signal
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 10, weight: .bold))
            }
            Text(text).font(.system(size: 11, weight: .bold, design: .rounded))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(color)
        .background(Capsule().fill(color.opacity(0.15)))
        .overlay(Capsule().stroke(color.opacity(0.4), lineWidth: 0.5))
    }
}

/// Pulsing live dot.
struct LiveDot: View {
    var color: Color = PSRTheme.ok
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.35))
                .frame(width: 14, height: 14)
                .scaleEffect(pulse ? 1.3 : 0.7)
                .opacity(pulse ? 0 : 1)
            Circle().fill(color).frame(width: 7, height: 7)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}

/// Placeholder shown when a list has no content. Always explains *why* honestly.
struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(PSRTheme.signal)
            Text(title).font(.headline).foregroundStyle(PSRTheme.textPrimary)
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(PSRTheme.textSecondary)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(PSRTheme.signal)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }
}

/// Screen background modifier.
struct PSRScreen: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(PSRTheme.backgroundGradient.ignoresSafeArea())
    }
}

extension View {
    func psrScreen() -> some View { modifier(PSRScreen()) }
}
