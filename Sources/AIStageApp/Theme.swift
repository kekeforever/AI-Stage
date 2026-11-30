#if os(macOS)
import AppKit
import SwiftUI
import AIStageCore

enum StageTint {
    static func color(for state: AgentWorkState) -> Color {
        switch state {
        case .running:
            return Color(red: 0.98, green: 0.56, blue: 0.14)
        case .launching:
            return Color(red: 0.24, green: 0.64, blue: 0.98)
        case .awaitingReview:
            return Color(red: 0.96, green: 0.27, blue: 0.35)
        case .finished:
            return Color(red: 0.16, green: 0.77, blue: 0.49)
        case .idle:
            return Color(red: 0.45, green: 0.52, blue: 0.64)
        case .notRunning:
            return Color.secondary.opacity(0.65)
        }
    }

    static func symbol(for state: AgentWorkState) -> String {
        switch state {
        case .running: return "bolt.fill"
        case .launching: return "sparkles"
        case .awaitingReview: return "exclamationmark.bubble.fill"
        case .finished: return "checkmark.circle.fill"
        case .idle: return "moon.stars"
        case .notRunning: return "circle.dotted"
        }
    }

    static let brandGradient = LinearGradient(
        colors: [
            Color(red: 0.34, green: 0.38, blue: 0.98),
            Color(red: 0.20, green: 0.68, blue: 0.96),
            Color(red: 0.18, green: 0.80, blue: 0.62)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let subtleHeroGlow = LinearGradient(
        colors: [
            Color(red: 0.35, green: 0.40, blue: 0.98).opacity(0.12),
            Color(red: 0.18, green: 0.72, blue: 0.92).opacity(0.06),
            Color.clear
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct BrandEmblem: View {
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white,
                            Color(red: 0.93, green: 0.95, blue: 0.99)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            HStack(spacing: size * 0.08) {
                RoundedRectangle(cornerRadius: size * 0.08, style: .continuous)
                    .fill(Color(red: 0.85, green: 0.89, blue: 0.96))
                    .frame(width: size * 0.17, height: size * 0.54)
                    .overlay(
                        VStack(spacing: size * 0.06) {
                            Circle().fill(Color(red: 0.23, green: 0.51, blue: 0.96)).frame(width: size * 0.075, height: size * 0.075)
                            Circle().fill(Color(red: 0.16, green: 0.77, blue: 0.52)).frame(width: size * 0.075, height: size * 0.075)
                            Circle().fill(Color(red: 0.96, green: 0.45, blue: 0.36)).frame(width: size * 0.075, height: size * 0.075)
                        }
                    )
                RoundedRectangle(cornerRadius: size * 0.11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.24, green: 0.54, blue: 0.98),
                                Color(red: 0.38, green: 0.40, blue: 0.96)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: size * 0.39, height: size * 0.54)
                    .overlay(
                        Image(systemName: "sparkle")
                            .font(.system(size: size * 0.21, weight: .bold))
                            .foregroundStyle(.white)
                    )
            }
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 3, y: 1)
    }
}

struct KeyCapView: View {
    var label: String
    var compact: Bool = false

    var body: some View {
        Text(label)
            .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, compact ? 4.5 : 6)
            .padding(.vertical, compact ? 1.5 : 2)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
            )
    }
}

struct MiniProgressBar: View {
    var fraction: Double
    var tint: Color

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(tint)
                    .frame(width: max(clamped > 0.01 ? 4 : 0, proxy.size.width * clamped))
            }
        }
        .frame(height: 4)
    }
}
#endif
