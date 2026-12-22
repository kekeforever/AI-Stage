#if os(macOS)
import SwiftUI
import AIStageCore

struct SettingsView: View {
    @ObservedObject var stage: StageController

    var body: some View {
        ZStack(alignment: .top) {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
            StageTint.subtleHeroGlow
                .frame(height: 180)
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    layoutSection
                    behaviorAndNotificationSection
                    appsSection
                    permissionAndBackupSection
                    shortcutSection
                    footer
                }
                .padding(.top, 36)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            BrandEmblem(size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text("偏好设置")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text("定制控制条形态、窗口切换策略、系统通知与应用目录")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var layoutSection: some View {
        SettingsCard(title: "外观与控制条", icon: "sidebar.left") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    LayoutOptionCard(
                        title: "左侧常驻边栏",
                        subtitle: "垂直排列",
                        selected: stage.config.layout == .leftSidebar,
                        layout: .leftSidebar
                    ) {
                        stage.setLayout(.leftSidebar)
                    }

                    LayoutOptionCard(
                        title: "顶部横向标签",
                        subtitle: "浏览器式标签栏",
                        selected: stage.config.layout == .topTabStrip,
                        layout: .topTabStrip
                    ) {
                        stage.setLayout(.topTabStrip)
                    }

                    LayoutOptionCard(
                        title: "多屏灵动岛",
                        subtitle: "屏幕顶部胶囊",
                        selected: stage.config.layout == .island,
                        layout: .island
                    ) {
                        stage.setLayout(.island)
                    }
                }

                Divider().opacity(0.5)

                if stage.config.layout != .island {
                    Toggle("展开显示应用名称与实时状态", isOn: expandedBinding)
                }
                Toggle("控制条和总览始终置顶（切换至其他软件时不遮挡）", isOn: alwaysOnTopBinding)

                Text(stage.config.layout == .island ? "每块屏幕可独立展开。点击刘海或顶部胶囊切换，拖动图标同步排序。波形旁显示运行数，红色叹号旁显示待审核数。" : stage.config.layout == .leftSidebar
                     ? "展开后侧栏宽 200pt，折叠后为 64pt 精致图标栏。"
                     : "顶部标签栏高度固定为 56pt，展开设置会同步决定标签内是否显示文字。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var behaviorAndNotificationSection: some View {
        SettingsCard(title: "窗口调度与提醒", icon: "bell.badge") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("切换 AI 时自动隐藏其余托管应用", isOn: hideBinding)
                Toggle("使用“屏幕外停放”代替系统隐藏", isOn: parkBinding)
                    .disabled(!stage.config.autoHideOthers)

                Text("默认推荐系统隐藏，Mission Control 更整洁；关闭或退出 AI Stage 时会自动还原所有隐藏与停放的窗口。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider().opacity(0.5).padding(.vertical, 2)

                Toggle("后台 AI 进入「等待审核」或「任务结束」时发送系统通知", isOn: notificationsBinding)
                Toggle("状态变更时播放轻柔提示音", isOn: soundBinding)
            }
        }
    }

    private var appsSection: some View {
        SettingsCard(title: "托管应用 (\(stage.config.apps.count))", icon: "square.stack.3d.up") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    StageButton(title: "扫描支持的应用", systemImage: "sparkle.magnifyingglass", prominent: true, compact: true) {
                        stage.discoverInstalledApps()
                    }
                    StageButton(title: "手动添加 .app", systemImage: "plus", compact: true) {
                        stage.pickAndAddApplications()
                    }
                    Spacer()
                    StageButton(title: "恢复默认预置", systemImage: "arrow.counterclockwise", compact: true) {
                        stage.resetCatalogToDefaults()
                    }
                }

                if stage.config.apps.isEmpty {
                    Text("应用列表为空，请点击上方按钮扫描或手动添加。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 6) {
                        ForEach(stage.config.apps) { app in
                            HStack(spacing: 10) {
                                AppIconView(image: stage.icons[app.id], name: app.displayName, size: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(app.displayName)
                                            .font(.system(size: 13, weight: .semibold))
                                        if !FileManager.default.fileExists(atPath: app.path) {
                                            Text("未安装")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                    Text(app.path)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if let shortcut = AppListEditor.shortcutLabel(for: app.order) {
                                    KeyCapView(label: shortcut, compact: true)
                                }
                                IconButton(systemImage: "chevron.up", help: "上移", size: 24) {
                                    stage.moveApp(app.id, by: -1)
                                }
                                .disabled(app.order == 0)
                                .opacity(app.order == 0 ? 0.35 : 1)

                                IconButton(systemImage: "chevron.down", help: "下移", size: 24) {
                                    stage.moveApp(app.id, by: 1)
                                }
                                .disabled(app.order == stage.config.apps.count - 1)
                                .opacity(app.order == stage.config.apps.count - 1 ? 0.35 : 1)

                                IconButton(systemImage: "trash", help: "移出列表", tint: .red, size: 24) {
                                    stage.removeApp(app.id)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    private var permissionAndBackupSection: some View {
        SettingsCard(title: "权限与配置备份", icon: "checkmark.shield") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    PulseDot(
                        color: stage.accessibilityTrusted ? .green : .orange,
                        pulsing: !stage.accessibilityTrusted
                    )
                    Text(stage.accessibilityTrusted ? "辅助功能权限：已授权" : "辅助功能权限：尚未授权")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    StageButton(title: "打开系统设置", systemImage: "lock.open", prominent: !stage.accessibilityTrusted, compact: true) {
                        stage.openAccessibilitySettings()
                    }
                    StageButton(title: "重新检查", systemImage: "arrow.clockwise", compact: true) {
                        stage.recheckAccessibility()
                    }
                }

                Divider().opacity(0.5)

                HStack(spacing: 8) {
                    Text("配置文件备份与迁移")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    StageButton(title: "导出配置…", systemImage: "square.and.arrow.up", compact: true) {
                        stage.exportConfiguration()
                    }
                    StageButton(title: "导入配置…", systemImage: "square.and.arrow.down", compact: true) {
                        stage.importConfiguration()
                    }
                }
            }
        }
    }

    private var shortcutSection: some View {
        SettingsCard(title: "全局快捷键", icon: "command") {
            VStack(alignment: .leading, spacing: 8) {
                shortcutRow("⌥0", "打开或关闭 AI Stage 总览面板")
                shortcutRow("⌥1 – ⌥9", "一键切换并吸附列表中的第 1 至第 9 个应用")
                shortcutRow("⌥`", "在最近使用的两个应用之间极速闪切")
                Text("全局快捷键基于 Carbon RegisterEventHotKey 注册，在任意桌面空间均可即时响应。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
    }

    private func shortcutRow(_ keys: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            KeyCapView(label: keys)
                .frame(width: 78, alignment: .leading)
            Text(detail)
                .font(.system(size: 12.5))
            Spacer()
        }
    }

    private var footer: some View {
        HStack {
            Text("AI Stage 1.2.0 · com.lieast.aistage")
            Spacer()
            Text("配置文件：~/Library/Application Support/AIStage/config.json")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }

    private var expandedBinding: Binding<Bool> {
        Binding(
            get: { stage.config.sidebarExpanded },
            set: { newValue in
                guard newValue != stage.config.sidebarExpanded else { return }
                stage.toggleExpanded()
            }
        )
    }

    private var alwaysOnTopBinding: Binding<Bool> {
        Binding(get: { stage.config.stripAlwaysOnTop }, set: { stage.setStripAlwaysOnTop($0) })
    }

    private var hideBinding: Binding<Bool> {
        Binding(get: { stage.config.autoHideOthers }, set: { stage.setAutoHideOthers($0) })
    }

    private var parkBinding: Binding<Bool> {
        Binding(get: { stage.config.parkInsteadOfHide }, set: { stage.setParkInsteadOfHide($0) })
    }

    private var notificationsBinding: Binding<Bool> {
        Binding(get: { stage.config.notificationsEnabled }, set: { stage.setNotificationsEnabled($0) })
    }

    private var soundBinding: Binding<Bool> {
        Binding(get: { stage.config.notificationSound }, set: { stage.setNotificationSound($0) })
    }
}

private struct SettingsCard<Content: View>: View {
    var title: String
    var icon: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.system(size: 14, weight: .bold))
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct LayoutOptionCard: View {
    var title: String
    var subtitle: String
    var selected: Bool
    var layout: DockLayout
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .frame(width: 54, height: 38)
                    if layout == .island {
                        VStack(spacing: 3) {
                            Capsule().fill(.black).frame(width: 25, height: 8)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(.cyan).frame(width: 2, height: 5).padding(.leading, 4)
                                }
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.primary.opacity(0.12))
                                .frame(width: 46, height: 20)
                        }
                    } else if layout == .leftSidebar {
                        HStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(selected ? Color.accentColor : Color.secondary.opacity(0.45))
                                .frame(width: 12, height: 30)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.primary.opacity(0.12))
                                .frame(width: 31, height: 30)
                        }
                    } else {
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 2.5)
                                .fill(selected ? Color.accentColor : Color.secondary.opacity(0.45))
                                .frame(width: 46, height: 8)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.primary.opacity(0.12))
                                .frame(width: 46, height: 20)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.09), lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }
}
#endif
