#if os(macOS)
import AppKit
import SwiftUI
import AIStageCore

struct StripRootView: View {
    @ObservedObject var stage: StageController

    private var topBar: Bool { stage.config.layout == .topTabStrip }
    private var chromeRadius: CGFloat { topBar ? 15 : 18 }

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .hudWindow)
            StageTint.subtleHeroGlow
                .allowsHitTesting(false)
            if topBar {
                tabStrip
            } else {
                sidebar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .clipShape(RoundedRectangle(cornerRadius: chromeRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: chromeRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.22), Color.primary.opacity(0.10)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        )
        .background(StripCornerSync(radius: chromeRadius))
    }

    private var sidebar: some View {
        let expanded = stage.config.sidebarExpanded
        return VStack(spacing: 0) {
            VStack(spacing: 7) {
                dragGrip
                brandHeader(expanded: expanded)
                taskCounter(compact: !expanded)
                if stage.isSplitActive {
                    splitBanner(expanded: expanded)
                }
                if !stage.accessibilityTrusted {
                    trustWarning(expanded: expanded)
                }
            }

            hairline
                .padding(.vertical, 8)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 5) {
                    ForEach(stage.config.apps) { app in
                        AppStripButton(stage: stage, app: app, expanded: expanded, horizontal: false)
                    }
                }
                .padding(.vertical, 2)
            }

            if let message = stage.statusMessage, expanded {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                    Text(message)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.top, 6)
            }

            hairline
                .padding(.vertical, 8)

            StripControls(stage: stage, vertical: !expanded)
        }
        .padding(.top, 10)
        .padding(.horizontal, expanded ? 9 : 6)
        .padding(.bottom, 9)
    }

    private var tabStrip: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                dragGrip
                BrandEmblem(size: 24)
                islandButton
                taskCounter(compact: true)
            }
            .fixedSize(horizontal: true, vertical: false)

            hairlineVertical

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(stage.config.apps) { app in
                        AppStripButton(
                            stage: stage,
                            app: app,
                            expanded: stage.config.sidebarExpanded,
                            horizontal: true
                        )
                    }
                }
            }
            .layoutPriority(1)

            if stage.isSplitActive {
                IconButton(systemImage: "rectangle.split.2x1.slash", help: "退出双栏分屏", active: true) {
                    stage.exitSplitMode()
                }
            }

            hairlineVertical

            if !stage.accessibilityTrusted {
                trustIcon
            }
            StripControls(stage: stage, vertical: false)
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(height: 40)
        .padding(.leading, 10)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
    }

    private var dragGrip: some View {
        ScreenDragHandle(
            onBegan: { stage.beginWorkspaceDrag() },
            onDelta: { dx, dy in stage.updateWorkspaceDrag(dx: dx, dy: dy) },
            onEnded: { stage.endWorkspaceDrag() }
        )
        .frame(width: topBar ? 16 : nil, height: topBar ? 30 : 14)
        .frame(maxWidth: topBar ? 16 : .infinity)
        .overlay(gripMark)
        .help("按住拖动可整体平移 AI Stage 工作区与吸附窗口")
    }

    private var gripMark: some View {
        Group {
            if topBar {
                VStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: 3) {
                            Circle().frame(width: 2.2, height: 2.2)
                            Circle().frame(width: 2.2, height: 2.2)
                        }
                    }
                }
            } else {
                Capsule()
                    .frame(width: 28, height: 3.5)
            }
        }
        .foregroundStyle(Color.primary.opacity(0.24))
        .allowsHitTesting(false)
    }

    private var islandButton: some View {
        Button { stage.setLayout(.island) } label: {
            HStack(spacing: 4) {
                Capsule().fill(.cyan).frame(width: 2.5, height: 11)
                Image(systemName: "arrow.up.to.line")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 34, height: 21)
            .background(.black, in: Capsule())
            .frame(width: 38, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("回到屏幕顶部灵动岛")
        .help("回到屏幕顶部灵动岛")
    }

    @ViewBuilder
    private func brandHeader(expanded: Bool) -> some View {
        if expanded {
            HStack(spacing: 9) {
                BrandEmblem(size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("AI Stage")
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    Text("多模型聚合工作台")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                islandButton
            }
        } else {
            BrandEmblem(size: 30)
            islandButton
        }
    }

    @ViewBuilder
    private func splitBanner(expanded: Bool) -> some View {
        if expanded {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.split.2x1.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("双栏并排中")
                    .font(.system(size: 10.5, weight: .semibold))
                Spacer(minLength: 0)
                Button("互换") { stage.swapSplitPanes() }
                    .font(.system(size: 10, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                Button("退出") { stage.exitSplitMode() }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            IconButton(systemImage: "rectangle.split.2x1.slash", help: "退出双栏分屏", active: true, size: 26) {
                stage.exitSplitMode()
            }
        }
    }

    private func taskCounter(compact: Bool) -> some View {
        let summary = FleetMetrics.summarize(Array(stage.snapshots.values))
        let counts = [
            StatusCount(id: "run", title: "跑", count: summary.working, color: StageTint.color(for: .running)),
            StatusCount(id: "review", title: "审", count: summary.awaitingReview, color: StageTint.color(for: .awaitingReview)),
            StatusCount(id: "done", title: "完", count: summary.justFinished, color: StageTint.color(for: .finished)),
            StatusCount(id: "idle", title: "闲", count: summary.idle, color: StageTint.color(for: .idle))
        ]
        return Group {
            if !stage.config.apps.isEmpty {
                Button {
                    stage.toggleOverview()
                } label: {
                    HStack(spacing: compact ? 4 : 7) {
                        ForEach(counts) { item in
                            HStack(spacing: 2.5) {
                                if topBar || !compact {
                                    Circle()
                                        .fill(item.color)
                                        .frame(width: 5.5, height: 5.5)
                                }
                                if !compact {
                                    Text(item.title)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(item.count > 0 ? item.color : .secondary)
                                }
                                Text("\(item.count)")
                                    .font(.system(size: compact ? 10 : 11, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(item.count > 0 ? item.color : .secondary)
                            }
                            .fixedSize()
                        }
                    }
                    .padding(.horizontal, compact ? 6 : 9)
                    .padding(.vertical, 4.5)
                    .frame(maxWidth: topBar ? nil : .infinity)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help("运行中 \(summary.working) · 等待审核 \(summary.awaitingReview) · 任务结束 \(summary.justFinished) · 空闲 \(summary.idle)（点击打开总览 ⌥0）")
            }
        }
    }

    private func trustWarning(expanded: Bool) -> some View {
        Button {
            stage.openOverview()
        } label: {
            if expanded {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text("未授权辅助功能 · 点击查看")
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                trustIcon
            }
        }
        .buttonStyle(.plain)
        .help("辅助功能未开启：仍可切换应用与监测进程，开启后支持窗口自动吸附")
    }

    private var trustIcon: some View {
        Button {
            stage.openOverview()
        } label: {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.orange)
                .frame(width: 26, height: 26)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("辅助功能未开启：点击打开授权引导")
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.09))
            .frame(height: 1)
    }

    private var hairlineVertical: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(width: 1, height: 22)
    }
}

private struct StatusCount: Identifiable {
    var id: String
    var title: String
    var count: Int
    var color: Color
}

private struct StripCornerSync: NSViewRepresentable {
    var radius: CGFloat

    func makeNSView(context: Context) -> RadiusView {
        let view = RadiusView()
        view.radius = radius
        return view
    }

    func updateNSView(_ view: RadiusView, context: Context) {
        view.radius = radius
        view.apply()
    }
}

private final class RadiusView: NSView {
    var radius: CGFloat = 18

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply()
    }

    override func layout() {
        super.layout()
        apply()
    }

    func apply() {
        guard let layer = window?.contentView?.layer else { return }
        guard layer.cornerRadius != radius else { return }
        layer.cornerRadius = radius
        layer.masksToBounds = true
    }
}

private struct StripAction: Identifiable {
    var id: String
    var systemImage: String
    var help: String
    var active: Bool
    var run: () -> Void
}

private struct StripControls: View {
    @ObservedObject var stage: StageController
    var vertical: Bool

    var body: some View {
        let actions = makeActions()
        Group {
            if vertical {
                VStack(spacing: 4) {
                    ForEach(actions) { action in
                        IconButton(systemImage: action.systemImage, help: action.help, active: action.active, size: 28, action: action.run)
                    }
                    AlignMenu(stage: stage)
                }
            } else {
                HStack(spacing: 4) {
                    ForEach(actions) { action in
                        IconButton(systemImage: action.systemImage, help: action.help, active: action.active, size: 27, action: action.run)
                    }
                    AlignMenu(stage: stage)
                }
            }
        }
    }

    private func makeActions() -> [StripAction] {
        [
            StripAction(
                id: "overview",
                systemImage: "square.grid.2x2.fill",
                help: "打开总览面板 (⌥0)",
                active: stage.overviewPresented
            ) {
                stage.toggleOverview()
            },
            StripAction(
                id: "pin",
                systemImage: stage.config.stripAlwaysOnTop ? "pin.fill" : "pin.slash",
                help: stage.config.stripAlwaysOnTop ? "控制条已置顶（点击取消置顶）" : "将控制条始终置顶",
                active: stage.config.stripAlwaysOnTop
            ) {
                stage.setStripAlwaysOnTop(!stage.config.stripAlwaysOnTop)
            },
            StripAction(
                id: "layout",
                systemImage: stage.config.layout == .leftSidebar ? "rectangle.topthird.inset.filled" : "sidebar.left",
                help: stage.config.layout == .leftSidebar ? "切换为顶部横向标签栏" : "切换为左侧垂直边栏",
                active: false
            ) {
                stage.setLayout(stage.config.layout == .leftSidebar ? .topTabStrip : .leftSidebar)
            },
            StripAction(
                id: "width",
                systemImage: stage.config.sidebarExpanded ? "arrow.right.to.line.compact" : "arrow.left.to.line.compact",
                help: stage.config.sidebarExpanded ? "折叠为紧凑图标栏" : "展开显示名称与状态",
                active: false
            ) {
                stage.toggleExpanded()
            },
            StripAction(
                id: "settings",
                systemImage: "gearshape.fill",
                help: "偏好设置",
                active: false
            ) {
                stage.openSettings()
            }
        ]
    }
}

private struct AlignMenu: View {
    @ObservedObject var stage: StageController

    var body: some View {
        Menu {
            Section("工作区预设尺寸") {
                ForEach(WorkspacePreset.allCases, id: \.rawValue) { preset in
                    Button(preset.menuTitle) {
                        stage.applyWorkspacePreset(preset)
                    }
                }
            }
            Divider()
            Button("重新对齐当前窗口") {
                stage.alignAllRunningWindows()
            }
            Button("在最近两个应用间闪切 (⌥`)") {
                stage.swapWithPreviousApp()
            }
            if stage.isSplitActive {
                Divider()
                Button("互换左右分屏窗口") { stage.swapSplitPanes() }
                Button("退出双栏分屏") { stage.exitSplitMode() }
            }
        } label: {
            Image(systemName: "macwindow.on.rectangle")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 27, height: 27)
                .background(
                    Color.primary.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 27, height: 27)
        .help("窗口对齐与分屏工具")
    }
}

private struct IslandSelectionGlow: ViewModifier {
    let breathing: Bool
    let color: Color
    let radius: CGFloat

    func body(content: Content) -> some View {
        if breathing {
            content.phaseAnimator([false, true]) { icon, peak in
                icon.shadow(color: .white.opacity(peak ? 0.95 : 0.32), radius: peak ? 3.4 : 1.6)
                    .shadow(color: .white.opacity(peak ? 0.38 : 0.05), radius: 4)
            } animation: { _ in
                .easeInOut(duration: 1.4)
            }
        } else {
            content.shadow(color: color, radius: radius)
        }
    }
}

private struct IslandStatusDot: View {
    let state: AgentWorkState
    let animate: Bool

    private var color: Color {
        switch state {
        case .idle: return .green
        case .finished: return .mint
        case .running: return .orange
        case .awaitingReview: return .red
        default: return StageTint.color(for: state)
        }
    }

    var body: some View {
        let dot = Circle().fill(color)
            .frame(width: 4.5, height: 4.5)
            .overlay(Circle().stroke(.black, lineWidth: 0.9))
        if animate && (state == .running || state == .awaitingReview || state == .launching) {
            dot.phaseAnimator([false, true]) { light, peak in
                light.shadow(color: color.opacity(peak ? 0.9 : 0.35), radius: peak ? 2 : 0.8)
            } animation: { _ in
                .easeInOut(duration: state == .awaitingReview ? 0.85 : 1.25)
            }
        } else {
            dot.shadow(color: color.opacity(0.6), radius: 1.3)
        }
    }
}

struct AppStripButton: View {
    @ObservedObject var stage: StageController
    var app: ManagedApp
    var expanded: Bool
    var horizontal: Bool
    var islandHeight: CGFloat? = nil
    var usesStatusDot = false
    var islandExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceIconMotion

    // Notion reports app presence only. Keep it out of task counts and alerts.
    private func barState(_ snapshot: AppRuntimeSnapshot) -> AgentWorkState? {
        if snapshot.tracksWorkStatus { return snapshot.workState }
        guard app.bundleIdentifier == "notion.id" else { return nil }
        switch snapshot.lifecycle {
        case .notRunning: return .notRunning
        case .launching: return .launching
        case .ready, .background, .noWindow: return .idle
        }
    }

    var body: some View {
        let snapshot = stage.snapshot(for: app)
        let isPrimary = stage.selectedAppID == app.id
        let isSecondary = stage.secondaryAppID == app.id
        let selected = stage.frontmostAppID == app.id
        let hovering = stage.hoveredAppID == app.id
        let shortcut = AppListEditor.shortcutLabel(for: app.order)
        let tint = StageTint.color(for: snapshot.workState)

        let icon = label(snapshot: snapshot, tint: tint, shortcut: shortcut, selected: selected,
                         isPrimary: isPrimary, isSecondary: isSecondary, hovering: hovering)
        Group {
            if islandHeight != nil {
                icon
                    .onTapGesture { stage.selectApp(id: app.id) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { stage.selectApp(id: app.id) }
            } else {
                Button { stage.selectApp(id: app.id) } label: { icon }
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: horizontal, vertical: false)
        .onHover { stage.setStripHover(app.id, hovering: $0) }
        .help(helpText(snapshot: snapshot, shortcut: shortcut))
        .contextMenu {
            Button("切换为主窗口") { stage.selectApp(id: app.id) }
            Button(isSecondary ? "退出双栏分屏" : "在右侧并排分屏对比") {
                stage.toggleSplitApp(app.id)
            }
            Divider()
            Button("启动") { stage.launch(app.id) }
                .disabled(snapshot.lifecycle != .notRunning)
            Button("退出应用") { stage.quitApp(app.id) }
                .disabled(snapshot.lifecycle == .notRunning)
            Button("在 Finder 中显示") { stage.revealInFinder(app.id) }
            if snapshot.tracksWorkStatus {
                Divider()
                Button("标记为等待审核") { stage.markAwaitingReview(app.id) }
                Button("标记已读（设为空闲）") { stage.markIdle(app.id) }
            }
            Divider()
            Button("上移") { stage.moveApp(app.id, by: -1) }
                .disabled(app.order == 0)
            Button("下移") { stage.moveApp(app.id, by: 1) }
                .disabled(app.order == stage.config.apps.count - 1)
            Button("从列表移出") { stage.removeApp(app.id) }
        }
        .accessibilityLabel(accessibilityText(snapshot: snapshot))
    }

    @ViewBuilder
    private func label(
        snapshot: AppRuntimeSnapshot,
        tint: Color,
        shortcut: String?,
        selected: Bool,
        isPrimary: Bool,
        isSecondary: Bool,
        hovering: Bool
    ) -> some View {
        if let height = islandHeight {
            let state = barState(snapshot)
            let hoveringIcon = hovering && !reduceIconMotion
            let scale: CGFloat = usesStatusDot
                ? (hoveringIcon ? 1.22 : (selected ? 25.0 / 21.0 : 1))
                : (hoveringIcon ? 1.14 : (selected ? 1.09 : 1))
            let side = usesStatusDot ? min(21, height - 5) : min(23, height - 7)
            let glow = Color.white
            VStack(spacing: 1) {
                AppIconView(image: stage.icons[app.id], name: app.displayName, size: side)
                    .modifier(IslandSelectionGlow(
                        breathing: selected && islandExpanded && !reduceIconMotion,
                        color: selected ? glow.opacity(usesStatusDot ? 0.65 : 0.46) : .clear,
                        radius: usesStatusDot ? 2 : 3.5
                    ))
                    .scaleEffect(scale, anchor: usesStatusDot ? .center : .bottom)
                    .animation(reduceIconMotion ? nil : .spring(duration: 0.2, bounce: 0.15), value: scale)
                if !usesStatusDot, let state {
                    Capsule()
                        .fill(state == .notRunning ? Color.primary.opacity(0.22) : StageTint.color(for: state))
                        .frame(width: 12, height: 2)
                }
            }
            .frame(width: 31, height: height - 2)
            .overlay {
                if usesStatusDot, let state, state != .notRunning {
                    IslandStatusDot(state: state, animate: islandExpanded && !reduceIconMotion)
                        .offset(x: 9, y: 7)
                        .allowsHitTesting(false)
                }
            }
            .background {
                if !usesStatusDot {
                    RadialGradient(colors: [glow.opacity(0.56), glow.opacity(0.22), .clear],
                                   center: UnitPoint(x: 0.5, y: 0.43), startRadius: 2, endRadius: 17)
                        .frame(width: 34, height: 34)
                        .opacity(selected ? 1 : (hovering ? 0.42 : 0))
                        .allowsHitTesting(false)
                }
            }
            .animation(usesStatusDot && !reduceIconMotion ? .easeInOut(duration: 0.32) : nil, value: state)
            .animation(.easeInOut(duration: 0.18), value: selected)
            .animation(.easeOut(duration: 0.13), value: hovering)
            .frame(height: height)
            .contentShape(Rectangle())
        } else if horizontal {
            horizontalLabel(snapshot: snapshot, tint: tint, isSecondary: isSecondary)
                .frame(height: 38)
                .padding(.horizontal, expanded ? 10 : 0)
                .frame(width: expanded ? nil : 40)
                .background(pillFill(selected: selected, isSecondary: isSecondary, hovering: hovering))
                .overlay(pillStroke(selected: selected, isSecondary: isSecondary))
        } else {
            ZStack(alignment: .leading) {
                sidebarLabel(
                    snapshot: snapshot,
                    tint: tint,
                    shortcut: shortcut,
                    isPrimary: isPrimary,
                    isSecondary: isSecondary
                )
                .padding(.leading, expanded ? 9 : 4)
                .padding(.trailing, expanded ? 7 : 4)
                .padding(.vertical, 5.5)
                .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
                .background(pillFill(selected: selected, isSecondary: isSecondary, hovering: hovering))
                .overlay(pillStroke(selected: selected, isSecondary: isSecondary))

                if selected {
                    Capsule()
                        .fill(isSecondary ? Color.cyan : Color.accentColor)
                        .frame(width: 3, height: 18)
                        .padding(.leading, 1.5)
                }
            }
        }
    }

    private func horizontalLabel(snapshot: AppRuntimeSnapshot, tint: Color, isSecondary: Bool) -> some View {
        HStack(spacing: 8) {
            iconBadge(snapshot: snapshot, tint: tint, side: 24)
            if expanded {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(app.displayName)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        if isSecondary {
                            splitTag("副")
                        }
                    }
                    if snapshot.tracksWorkStatus {
                        liveStatusText(snapshot: snapshot, tint: tint)
                    }
                }
            }
        }
    }

    private func sidebarLabel(
        snapshot: AppRuntimeSnapshot,
        tint: Color,
        shortcut: String?,
        isPrimary: Bool,
        isSecondary: Bool
    ) -> some View {
        HStack(spacing: 9) {
            iconBadge(snapshot: snapshot, tint: tint, side: 30)
            if expanded {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(app.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        if stage.isSplitActive && isPrimary {
                            splitTag("主")
                        } else if isSecondary {
                            splitTag("副")
                        }
                        Spacer(minLength: 0)
                        if let shortcut {
                            KeyCapView(label: shortcut, compact: true)
                        }
                    }
                    if snapshot.tracksWorkStatus {
                        liveStatusText(snapshot: snapshot, tint: tint)
                    }
                }
            }
        }
    }

    private func splitTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 0.5)
            .background(text == "主" ? Color.accentColor : Color.cyan, in: Capsule())
    }

    @ViewBuilder
    private func liveStatusText(snapshot: AppRuntimeSnapshot, tint: Color) -> some View {
        if snapshot.workState == .running {
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                Text(StatusPresentation.runningTaskCaption(elapsed: snapshot.taskElapsed(at: context.date) ?? 0))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(tint)
                    .lineLimit(1)
            }
        } else {
            Text(staticStatusLine(snapshot))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
    }

    private func staticStatusLine(_ snapshot: AppRuntimeSnapshot) -> String {
        switch snapshot.workState {
        case .finished:
            return StatusPresentation.finishedTaskCaption(duration: snapshot.finishedTaskDuration ?? 0)
        default:
            if let missing = StatusPresentation.availabilityLabel(bundleExists: snapshot.bundleExists, lifecycle: snapshot.lifecycle) {
                return missing
            }
            return snapshot.workState.localizedTitle
        }
    }

    private func pillFill(selected: Bool, isSecondary: Bool, hovering: Bool) -> some View {
        let baseColor = isSecondary ? Color.cyan : Color.accentColor
        return RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(
                selected
                    ? baseColor.opacity(0.17)
                    : (hovering ? Color.primary.opacity(0.07) : Color.clear)
            )
    }

    private func pillStroke(selected: Bool, isSecondary: Bool) -> some View {
        let baseColor = isSecondary ? Color.cyan : Color.accentColor
        return RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(baseColor.opacity(selected ? 0.36 : 0), lineWidth: 1)
    }

    private func iconBadge(snapshot: AppRuntimeSnapshot, tint: Color, side: CGFloat) -> some View {
        let showsTask = snapshot.tracksWorkStatus
        let glow: Color? = showsTask && (snapshot.workState == .running || snapshot.workState == .awaitingReview) ? tint : nil
        return ZStack(alignment: .topTrailing) {
            VStack(spacing: 3) {
                AppIconView(
                    image: stage.icons[app.id],
                    name: app.displayName,
                    size: side,
                    highlightColor: glow
                )
                .opacity(snapshot.tracksWorkStatus && snapshot.lifecycle == .notRunning ? 0.62 : 1.0)
                if !expanded, let state = barState(snapshot) {
                    Capsule()
                        .fill(StageTint.color(for: state))
                        .frame(width: 14, height: 3)
                        .opacity(state == .notRunning ? 0.25 : 0.95)
                }
            }
            if showsTask && (snapshot.workState == .awaitingReview || snapshot.unread) {
                Circle()
                    .fill(snapshot.workState == .awaitingReview ? StageTint.color(for: .awaitingReview) : StageTint.color(for: .finished))
                    .frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.35), lineWidth: 1))
                    .offset(x: 2, y: -2)
            }
        }
        .frame(width: horizontal && !expanded ? 38 : nil)
    }

    private func helpText(snapshot: AppRuntimeSnapshot, shortcut: String?) -> String {
        var parts = [app.displayName]
        if let status = StatusPresentation.taskStatusLabel(snapshot: snapshot, now: Date()) {
            parts.append(status)
            if snapshot.lifecycle != .notRunning {
                parts.append(StatusPresentation.taskDetail(
                    cpu: snapshot.cpuPercent,
                    childCount: snapshot.childCount,
                    activeWorkers: snapshot.activeWorkerCount,
                    memoryMB: snapshot.memoryMB
                ))
            }
            if let badge = snapshot.dockBadge { parts.append("角标 \(badge)") }
        }
        if let shortcut { parts.append("快捷键 \(shortcut)") }
        parts.append("右键可开启双栏分屏对比")
        return parts.joined(separator: " · ")
    }

    private func accessibilityText(snapshot: AppRuntimeSnapshot) -> String {
        if let status = StatusPresentation.taskStatusLabel(snapshot: snapshot, now: Date()) {
            return "\(app.displayName)，\(status)"
        }
        return app.displayName
    }
}
#endif
