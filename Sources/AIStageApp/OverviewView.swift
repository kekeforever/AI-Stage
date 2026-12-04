#if os(macOS)
import SwiftUI
import AIStageCore

struct OverviewView: View {
    @ObservedObject var stage: StageController

    private var snapshots: [AppRuntimeSnapshot] {
        stage.config.apps.map { stage.snapshot(for: $0) }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
            StageTint.subtleHeroGlow
                .frame(height: 220)
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    kpiStrip
                    promptLauncherBar

                    if !stage.accessibilityTrusted {
                        OnboardingCard(stage: stage)
                    }
                    if stage.loadStatus == .recoveredFromCorrupt {
                        banner(
                            "检测到旧配置文件损坏，已自动恢复默认列表，原文件已备份为 config.corrupt.json。",
                            systemImage: "exclamationmark.triangle.fill",
                            tint: .orange
                        )
                    }
                    if let message = stage.statusMessage {
                        banner(message, systemImage: "sparkles", tint: .accentColor)
                    }

                    filterToolbar

                    if stage.config.apps.isEmpty {
                        emptyCatalogView
                    } else if stage.filteredApps.isEmpty {
                        emptyFilterView
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 320, maximum: 480), spacing: 14)],
                            spacing: 14
                        ) {
                            ForEach(stage.filteredApps) { app in
                                AppCardView(stage: stage, app: app)
                            }
                        }
                    }

                    footerNote
                }
                .padding(.top, 36)
                .padding(.horizontal, 26)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                titleBlock
                Spacer(minLength: 12)
                actionButtons
            }
            VStack(alignment: .leading, spacing: 12) {
                titleBlock
                actionButtons
            }
        }
    }

    private var titleBlock: some View {
        HStack(spacing: 12) {
            BrandEmblem(size: 42)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("AI Stage 总览")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                    KeyCapView(label: "⌥0")
                }
                Text(stage.hasCompletedFirstPoll
                     ? "本地多模型任务监控、窗口吸附与双栏协同中心"
                     : "正在采样本地 AI 进程树与会话信号…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 7) {
            StageButton(title: "自动适配对齐", systemImage: "aspectratio", prominent: true) {
                stage.applyWorkspacePreset(.balanced)
            }
            StageButton(title: "扫描本机 AI", systemImage: "sparkle.magnifyingglass") {
                stage.discoverInstalledApps()
            }
            StageButton(title: "全部启动", systemImage: "play.fill") {
                stage.launchAll()
            }
            StageButton(title: "全部隐藏", systemImage: "eye.slash") {
                stage.hideAll()
            }
            StageButton(title: "添加应用", systemImage: "plus") {
                stage.pickAndAddApplications()
            }
            IconButton(systemImage: "gearshape.fill", help: "偏好设置", size: 30) {
                stage.openSettings()
            }
        }
    }

    // MARK: - KPI Strip

    private var kpiStrip: some View {
        let fleet = FleetMetrics.summarize(snapshots)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                KPICard(
                    title: "运行中",
                    value: "\(fleet.working)",
                    subtitle: fleet.backgroundBusy > 0 ? "后台 \(fleet.backgroundBusy) 个" : "实时监控",
                    systemImage: "bolt.fill",
                    tint: StageTint.color(for: .running),
                    active: stage.overviewFilter == .running
                ) {
                    stage.overviewFilter = stage.overviewFilter == .running ? .all : .running
                }

                KPICard(
                    title: "等待审核",
                    value: "\(fleet.awaitingReview)",
                    subtitle: fleet.awaitingReview > 0 ? "需要确认" : "无阻塞",
                    systemImage: "exclamationmark.bubble.fill",
                    tint: StageTint.color(for: .awaitingReview),
                    active: stage.overviewFilter == .attention && fleet.awaitingReview > 0
                ) {
                    stage.overviewFilter = stage.overviewFilter == .attention ? .all : .attention
                }

                KPICard(
                    title: "任务完成",
                    value: "\(fleet.justFinished)",
                    subtitle: fleet.unread > 0 ? "\(fleet.unread) 项未读" : "均已查阅",
                    systemImage: "checkmark.circle.fill",
                    tint: StageTint.color(for: .finished),
                    active: stage.overviewFilter == .attention && fleet.justFinished > 0
                ) {
                    stage.overviewFilter = stage.overviewFilter == .attention ? .all : .attention
                }

                KPICard(
                    title: "活跃进程",
                    value: "\(fleet.running)/\(fleet.total)",
                    subtitle: "CPU \(StageFormat.cpu(fleet.totalCPUPercent))",
                    systemImage: "cpu",
                    tint: .accentColor,
                    active: stage.overviewFilter == .installed
                ) {
                    stage.overviewFilter = stage.overviewFilter == .installed ? .all : .installed
                }

                KPICard(
                    title: "总内存占用",
                    value: StageFormat.memory(fleet.totalMemoryMB),
                    subtitle: "含全部子进程树",
                    systemImage: "memorychip",
                    tint: Color(red: 0.56, green: 0.42, blue: 0.96),
                    active: false
                ) {
                    stage.overviewFilter = .all
                }
            }
        }
    }

    // MARK: - Quick Prompt Broadcast Launcher

    private var promptLauncherBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28, height: 28)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            TextField("输入提示词一键复制并直达目标 AI（支持按回车投递当前 AI，或点右侧图标快速切换对比）…", text: $stage.promptDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .onSubmit {
                    stage.copyPromptAndLaunchRunning()
                }

            if !stage.promptDraft.isEmpty {
                Button {
                    stage.promptDraft = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 5) {
                ForEach(stage.config.apps.prefix(6)) { app in
                    Button {
                        stage.sendPromptToApp(app.id)
                    } label: {
                        AppIconView(image: stage.icons[app.id], name: app.displayName, size: 22)
                    }
                    .buttonStyle(.plain)
                    .help("复制提示词并切换到 \(app.displayName)")
                }
            }

            StageButton(title: "复制并前往", systemImage: "doc.on.clipboard", compact: true) {
                stage.copyPromptAndLaunchRunning()
            }
            .disabled(stage.promptDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(stage.promptDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
    }

    // MARK: - Filter & Search Bar

    private var filterToolbar: some View {
        HStack(spacing: 8) {
            ForEach(OverviewFilter.allCases) { filter in
                let active = stage.overviewFilter == filter
                Button {
                    stage.overviewFilter = filter
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: filter.systemImage)
                            .font(.system(size: 11, weight: .semibold))
                        Text(filter.title)
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05),
                        in: Capsule()
                    )
                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 8)

            StageButton(title: "全部标为已读", systemImage: "checkmark.circle", compact: true) {
                stage.markAllIdle()
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField("搜索应用或窗口标题…", text: $stage.overviewSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .frame(width: 150)
                if !stage.overviewSearchQuery.isEmpty {
                    Button {
                        stage.overviewSearchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05), in: Capsule())
        }
    }

    private var emptyCatalogView: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("尚未添加本地 AI 应用")
                .font(.system(size: 16, weight: .semibold))
            Text("可一键扫描这台 Mac 上已安装的 AI 客户端，或手动从“应用程序”中选择。")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                StageButton(title: "扫描已安装 AI 应用", systemImage: "sparkle.magnifyingglass", prominent: true) {
                    stage.discoverInstalledApps()
                }
                StageButton(title: "手动选择 .app", systemImage: "plus") {
                    stage.pickAndAddApplications()
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(40)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var emptyFilterView: some View {
        VStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("当前筛选条件下没有匹配的应用")
                .font(.system(size: 14, weight: .semibold))
            StageButton(title: "清除筛选条件", systemImage: "arrow.counterclockwise", compact: true) {
                stage.overviewFilter = .all
                stage.overviewSearchQuery = ""
            }
        }
        .frame(maxWidth: .infinity)
        .padding(32)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func banner(_ text: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(0.24), lineWidth: 0.75)
        )
    }

    private var footerNote: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text(StatusCopy.heuristicNote)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 4)
    }
}

private struct KPICard: View {
    var title: String
    var value: String
    var subtitle: String
    var systemImage: String
    var tint: Color
    var active: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tint.opacity(0.15))
                        .frame(width: 36, height: 36)
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(value)
                        .font(.system(size: 18, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .frame(minWidth: 152, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(active ? tint.opacity(0.65) : Color.primary.opacity(0.09), lineWidth: active ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct AppCardView: View {
    @ObservedObject var stage: StageController
    var app: ManagedApp

    var body: some View {
        let snapshot = stage.snapshot(for: app)
        let shortcut = AppListEditor.shortcutLabel(for: app.order)
        let tint = StageTint.color(for: snapshot.workState)
        let isPrimary = stage.selectedAppID == app.id
        let isSecondary = stage.secondaryAppID == app.id
        let hovering = stage.hoveredCardID == app.id
        let highlightGlow: Color? = (snapshot.workState == .running || snapshot.workState == .awaitingReview) ? tint : nil

        VStack(alignment: .leading, spacing: 12) {
            // Card Header
            HStack(alignment: .top, spacing: 12) {
                AppIconView(
                    image: stage.icons[app.id],
                    name: app.displayName,
                    size: 46,
                    highlightColor: highlightGlow
                )

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(app.displayName)
                            .font(.system(size: 15.5, weight: .bold))
                            .lineLimit(1)
                        if let shortcut {
                            KeyCapView(label: shortcut, compact: true)
                        }
                        if isPrimary {
                            roleBadge("主窗口", color: .accentColor)
                        } else if isSecondary {
                            roleBadge("副分屏", color: .cyan)
                        }
                        if snapshot.tracksWorkStatus, let badge = snapshot.dockBadge {
                            Text(badge)
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1)
                                .background(Color.red, in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }

                    if snapshot.tracksWorkStatus || StatusPresentation.availabilityLabel(bundleExists: snapshot.bundleExists, lifecycle: snapshot.lifecycle) != nil {
                        HStack(spacing: 6) {
                            if snapshot.tracksWorkStatus {
                                StatusPill(state: snapshot.workState)
                            }
                            if let extra = StatusPresentation.availabilityLabel(bundleExists: snapshot.bundleExists, lifecycle: snapshot.lifecycle) {
                                Text(extra)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            if snapshot.tracksWorkStatus {
                taskStatusBanner(snapshot: snapshot, tint: tint)
                windowTitleRow(snapshot: snapshot)
                resourceGauges(snapshot: snapshot)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("不检测任务状态")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("仍可切换、吸附和调整顺序")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Text(app.bundleIdentifier)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Divider()
                .opacity(0.5)

            // Action Footer (Never overflows narrow cards)
            HStack(spacing: 6) {
                StageButton(
                    title: snapshot.lifecycle == .notRunning ? "启动并进入" : "切换至舞台",
                    systemImage: snapshot.lifecycle == .notRunning ? "play.fill" : "arrow.up.right.square.fill",
                    prominent: true,
                    compact: true
                ) {
                    stage.selectApp(id: app.id)
                }

                IconButton(
                    systemImage: isSecondary ? "rectangle.split.2x1.slash" : "rectangle.split.2x1",
                    help: isSecondary ? "退出双栏分屏" : "置于右侧并排分屏对比",
                    active: isSecondary,
                    tint: .cyan,
                    size: 28
                ) {
                    stage.toggleSplitApp(app.id)
                }

                if snapshot.tracksWorkStatus {
                    IconButton(
                        systemImage: "exclamationmark.bubble",
                        help: "手动标记为等待审核",
                        active: snapshot.workState == .awaitingReview,
                        tint: StageTint.color(for: .awaitingReview),
                        size: 28
                    ) {
                        stage.markAwaitingReview(app.id)
                    }

                    IconButton(
                        systemImage: "checkmark.circle",
                        help: "标记已读（设为空闲）",
                        size: 28
                    ) {
                        stage.markIdle(app.id)
                    }
                }

                Spacer(minLength: 0)

                if snapshot.tracksWorkStatus {
                    Text(lastActiveShort(snapshot))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Menu {
                    Button("启动应用") { stage.launch(app.id) }
                        .disabled(snapshot.lifecycle != .notRunning)
                    Button("退出进程") { stage.quitApp(app.id) }
                        .disabled(snapshot.lifecycle == .notRunning)
                    Button("在 Finder 中显示") { stage.revealInFinder(app.id) }
                    Divider()
                    Button("上移顺序") { stage.moveApp(app.id, by: -1) }
                        .disabled(app.order == 0)
                    Button("下移顺序") { stage.moveApp(app.id, by: 1) }
                        .disabled(app.order == stage.config.apps.count - 1)
                    Divider()
                    Button("从列表移出", role: .destructive) { stage.removeApp(app.id) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(15)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isPrimary
                        ? Color.accentColor.opacity(0.55)
                        : (hovering ? Color.primary.opacity(0.18) : Color.primary.opacity(0.08)),
                    lineWidth: isPrimary ? 1.5 : 1
                )
        )
        .shadow(color: .black.opacity(hovering ? 0.10 : 0.04), radius: hovering ? 10 : 4, y: 2)
        .onHover { stage.setCardHover(app.id, hovering: $0) }
    }

    private func taskStatusBanner(snapshot: AppRuntimeSnapshot, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if snapshot.workState == .running {
                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    Text(StatusPresentation.taskLine(snapshot: snapshot, now: context.date))
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(tint)
                }
            } else {
                Text(snapshot.stateReason.isEmpty ? StatusPresentation.taskLine(snapshot: snapshot, now: Date()) : snapshot.stateReason)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(snapshot.workState == .notRunning ? .secondary : tint)
            }

            if snapshot.lifecycle != .notRunning {
                Text("子进程 \(snapshot.childCount) 个 · 活跃工作进程 \(snapshot.activeWorkerCount) 个")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Text(app.bundleIdentifier)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func windowTitleRow(snapshot: AppRuntimeSnapshot) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "macwindow")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(snapshot.windowTitle ?? "暂无前台窗口标题")
                .font(.system(size: 11.5))
                .foregroundStyle(snapshot.windowTitle == nil ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private func resourceGauges(snapshot: AppRuntimeSnapshot) -> some View {
        HStack(spacing: 14) {
            gaugeCell(
                title: "CPU",
                value: StageFormat.cpu(snapshot.cpuPercent),
                fraction: min(snapshot.cpuPercent / 100.0, 1.0),
                tint: snapshot.cpuPercent > 25 ? .orange : .accentColor
            )
            gaugeCell(
                title: "内存",
                value: StageFormat.memory(snapshot.memoryMB),
                fraction: min(snapshot.memoryMB / 2048.0, 1.0),
                tint: Color(red: 0.52, green: 0.44, blue: 0.96)
            )
            VStack(alignment: .leading, spacing: 2) {
                Text("运行时长")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(snapshot.uptimeSeconds.map(StageFormat.uptime) ?? "—")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func roleBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.15), in: Capsule())
    }

    private func gaugeCell(title: String, value: String, fraction: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            }
            MiniProgressBar(fraction: fraction, tint: tint)
                .frame(width: 72)
        }
    }

    private func lastActiveShort(_ snapshot: AppRuntimeSnapshot) -> String {
        guard let date = snapshot.lastActiveAt else { return "" }
        return StageFormat.relative(from: date, to: Date())
    }
}
#endif
