#if os(macOS)
import AppKit
import SwiftUI
import AIStageCore

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
    }
}

struct ScreenDragHandle: NSViewRepresentable {
    var onBegan: () -> Void
    var onDelta: (Double, Double) -> Void
    var onEnded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DragHandleNSView {
        let view = DragHandleNSView()
        context.coordinator.bind(view, representable: self)
        return view
    }

    func updateNSView(_ view: DragHandleNSView, context: Context) {
        context.coordinator.bind(view, representable: self)
    }

    final class Coordinator {
        func bind(_ view: DragHandleNSView, representable: ScreenDragHandle) {
            view.onBegan = representable.onBegan
            view.onDelta = representable.onDelta
            view.onEnded = representable.onEnded
        }
    }
}

final class DragHandleNSView: NSView {
    var onBegan: (() -> Void)?
    var onDelta: ((Double, Double) -> Void)?
    var onEnded: (() -> Void)?
    private var start = NSPoint.zero

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        start = NSEvent.mouseLocation
        NSCursor.closedHand.push()
        onBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        let now = NSEvent.mouseLocation
        onDelta?(Double(now.x - start.x), Double(start.y - now.y))
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.pop()
        onEnded?()
    }
}

struct PulseDot: View {
    var color: Color
    var pulsing: Bool

    var body: some View {
        ZStack {
            if pulsing {
                Circle()
                    .fill(color.opacity(0.22))
                    .frame(width: 14, height: 14)
                Circle()
                    .stroke(color.opacity(0.65), lineWidth: 1.2)
                    .frame(width: 13, height: 13)
            }
            Circle()
                .fill(color)
                .frame(width: 7.5, height: 7.5)
                .shadow(color: pulsing ? color.opacity(0.6) : .clear, radius: 3)
        }
        .frame(width: 16, height: 16)
    }
}

struct AppIconView: View {
    var image: NSImage?
    var name: String
    var size: CGFloat
    var highlightColor: Color? = nil

    var body: some View {
        ZStack {
            if let highlightColor {
                RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                    .fill(highlightColor.opacity(0.20))
                    .frame(width: size + 4, height: size + 4)
                    .blur(radius: 3)
            }
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                } else {
                    ZStack {
                        StageTint.brandGradient.opacity(0.22)
                        Text(String(name.prefix(1)))
                            .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
            .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
        }
    }
}

struct StatusPill: View {
    var state: AgentWorkState

    var body: some View {
        let tint = StageTint.color(for: state)
        HStack(spacing: 4) {
            PulseDot(color: tint, pulsing: state == .running || state == .launching || state == .awaitingReview)
            Text(state.localizedTitle)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.leading, 5)
        .padding(.trailing, 9)
        .padding(.vertical, 2.5)
        .background(tint.opacity(0.13), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(tint.opacity(0.24), lineWidth: 0.75)
        )
    }
}

struct StageButton: View {
    var title: String
    var systemImage: String? = nil
    var prominent: Bool = false
    var compact: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 4 : 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                }
                Text(title)
                    .lineLimit(1)
            }
            .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
            .padding(.horizontal, compact ? 9 : 12)
            .padding(.vertical, compact ? 5 : 6.5)
            .background(backgroundView)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        prominent ? Color.white.opacity(0.20) : Color.primary.opacity(0.10),
                        lineWidth: 0.75
                    )
            )
            .shadow(color: prominent ? Color.accentColor.opacity(0.24) : .clear, radius: 5, y: 2)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var backgroundView: some View {
        if prominent {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.accentColor,
                            Color(red: 0.24, green: 0.44, blue: 0.96)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        } else {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        }
    }
}

struct IconButton: View {
    var systemImage: String
    var help: String
    var active: Bool = false
    var tint: Color = .accentColor
    var size: CGFloat = 28
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(active ? tint : Color.secondary)
                .frame(width: size, height: size)
                .background(
                    active
                        ? tint.opacity(0.18)
                        : Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(active ? tint.opacity(0.35) : Color.clear, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct OnboardingCard: View {
    @ObservedObject var stage: StageController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.orange.opacity(0.16))
                        .frame(width: 40, height: 40)
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("开启辅助功能，解锁自动窗口吸附与分屏对比")
                        .font(.system(size: 15, weight: .semibold))
                    Text("授权后 1.5 秒内自动生效，无需重启应用；绝不读取任何聊天内容。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 18) {
                stepBadge("1", "打开系统设置 → 隐私与安全性 → 辅助功能")
                stepBadge("2", "找到并开启 AI Stage 开关")
                stepBadge("3", "返回本窗口即可自动吸附对齐")
            }

            HStack(spacing: 10) {
                StageButton(title: "打开辅助功能设置", systemImage: "lock.open.fill", prominent: true) {
                    stage.openAccessibilitySettings()
                }
                StageButton(title: "重新检查状态", systemImage: "arrow.clockwise") {
                    stage.recheckAccessibility()
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.regularMaterial)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.orange.opacity(0.05))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    private func stepBadge(_ num: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Text(num)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.orange)
                .frame(width: 18, height: 18)
                .background(Color.orange.opacity(0.16), in: Circle())
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}
#endif
