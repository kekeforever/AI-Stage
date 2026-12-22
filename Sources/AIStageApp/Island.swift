#if os(macOS)
import AppKit
import SwiftUI
import AIStageCore
import Combine

private final class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isMovable = false
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class IslandController {
    private weak var stage: StageController?
    private var displays: [CGDirectDisplayID: DisplayIsland] = [:]
    private var subscriptions = Set<AnyCancellable>()
    private(set) var isVisible = false

    init(stage: StageController) {
        self.stage = stage
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        stage.$config.map { $0.apps.count }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
    }

    private func refresh() {
        guard isVisible, let stage else { return }
        var remaining = displays
        displays.removeAll()
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let key = id.uint32Value
            let panel = remaining.removeValue(forKey: key) ?? DisplayIsland(stage: stage)
            panel.show(on: screen, count: stage.config.apps.count)
            displays[key] = panel
        }
        for panel in remaining.values { panel.dispose() }
    }

    func show() {
        guard !isVisible else { return }
        isVisible = true
        refresh()
    }

    func hide() {
        isVisible = false
        for panel in displays.values { panel.dispose() }
        displays.removeAll()
    }
}

private final class DisplayIsland: ObservableObject {
    private let handle = IslandPanel()
    private let tray = IslandPanel()
    private weak var stage: StageController?
    @Published private(set) var compact = false
    @Published private(set) var expanded = false
    @Published private(set) var joined = false
    private var transitionID = 0
    private var geometry: IslandGeometry?


    init(stage: StageController) {
        self.stage = stage
        handle.hasShadow = false
        handle.acceptsMouseMovedEvents = true
        tray.hasShadow = false
        tray.acceptsMouseMovedEvents = true
        let grip = ClearHostingView(rootView: IslandSurface(stage: stage, island: self))
        grip.safeAreaRegions = []
        grip.sizingOptions = []
        handle.contentView = grip
        let row = ClearHostingView(rootView: IslandRow(stage: stage, island: self))
        row.safeAreaRegions = []
        row.sizingOptions = []
        tray.contentView = row
    }

    func show(on screen: NSScreen, count: Int) {
        let bounds = screen.frame
        var notch: CGRect?
        if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea, right.minX > left.maxX {
            notch = CGRect(x: left.maxX, y: left.minY, width: right.minX - left.maxX,
                           height: screen.safeAreaInsets.top)
        }
        let frames = IslandGeometry(screen: bounds, menuHeight: bounds.maxY - screen.visibleFrame.maxY,
                                    notch: notch, count: count)
        geometry = frames
        if compact != frames.compact {
            compact = frames.compact
            if compact { tray.orderOut(nil) }
            else if expanded { tray.orderFrontRegardless() }
        }
        handle.setFrame(compact && joined ? frames.expandedFrame : frames.grip, display: true)
        tray.setFrame(frames.tray, display: true)
        if !handle.isVisible { handle.orderFrontRegardless() }
    }

    func dispose() {
        transitionID += 1
        expanded = false
        joined = false
        tray.orderOut(nil)
        handle.orderOut(nil)
        // Hosting views observe this controller. Release them when a display disconnects.
        tray.contentView = nil
        handle.contentView = nil
    }

    func toggle() {
        let opening = !expanded
        if opening {
            guard stage?.config.apps.isEmpty == false else { stage?.openSettings(); return }
            if !joined {
                joined = true
                if compact, let geometry {
                    handle.setFrame(geometry.expandedFrame, display: true)
                } else {
                    tray.orderFrontRegardless()
                }
                let panel = compact ? handle : tray
                panel.contentView?.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
            }
        }

        transitionID += 1
        let current = transitionID
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration = opening ? 0.36 : 0.25
        let motion: Animation? = reduceMotion ? nil : .smooth(duration: duration)
        withAnimation(motion) { expanded = opening }
        guard !opening else { return }

        // Closing the panel must not wait for repeating icon animations to finish.
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0 : duration + 0.04)) { [weak self] in
            guard let self, current == self.transitionID, !self.expanded else { return }
            self.tray.orderOut(nil)
            self.joined = false
            if self.compact, let geometry = self.geometry {
                self.handle.setFrame(geometry.grip, display: true)
            }
        }
    }
}

private struct IslandSurface: View {
    @ObservedObject var stage: StageController
    @ObservedObject var island: DisplayIsland

    var body: some View {
        if island.compact && island.joined {
            GeometryReader { proxy in
                let width = max(0, proxy.size.width - 60)
                HStack(spacing: 0) {
                    IslandRow(stage: stage, island: island)
                        .frame(width: width)
                        .frame(width: island.expanded ? width : 0, alignment: .leading)
                        .clipped()
                    IslandGrip(stage: stage, island: island)
                        .frame(width: 60)
                }
                .background(.black, in: Capsule())
                .clipShape(Capsule())
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
            }
        } else {
            IslandGrip(stage: stage, island: island)
        }
    }
}

private struct IslandGrip: View {
    @ObservedObject var stage: StageController
    @ObservedObject var island: DisplayIsland
    @State private var hover = false

    var body: some View {
        Button { island.toggle() } label: {
            ZStack(alignment: .leading) {
                let radius: CGFloat = island.compact ? 16 : 11
                let leading: CGFloat = island.joined && island.expanded ? 0 : radius
                UnevenRoundedRectangle(topLeadingRadius: island.compact ? leading : 0,
                                       bottomLeadingRadius: leading, bottomTrailingRadius: radius,
                                       topTrailingRadius: island.compact ? radius : 0).fill(.black)
                if island.compact {
                    let summary = FleetMetrics.summarize(Array(stage.snapshots.values))
                    let review = summary.awaitingReview > 0
                    HStack(spacing: 4) {
                        Image(systemName: review ? "exclamationmark.circle.fill" : "waveform")
                            .foregroundStyle(review ? StageTint.color(for: .awaitingReview) : Color.white.opacity(0.85))
                        Text(String(review ? summary.awaitingReview : summary.working))
                            .monospacedDigit().foregroundStyle(.white)
                    }
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .padding(.leading, 19)
                    .help(review ? "等待审核：\(summary.awaitingReview)" : "运行中：\(summary.working)")
                }
                Capsule()
                    .fill(Color(red: 0.13, green: 0.72, blue: 1))
                    .frame(width: 3, height: (hover || island.expanded ? 21 : 15) - (island.compact ? 4 : 0))
                    .shadow(color: .cyan.opacity(hover || island.expanded ? 0.65 : 0.32), radius: 3)
                    .frame(width: 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
        .accessibilityLabel(island.expanded ? "收起应用" : "展开应用")
        .contextMenu {
            Button("打开总览") { stage.openOverview() }
            Button("偏好设置") { stage.openSettings() }
            Divider()
            Button("切换为左侧边栏") { stage.setLayout(.leftSidebar) }
            Button("切换为顶部标签栏") { stage.setLayout(.topTabStrip) }
        }
    }
}

private struct IslandRow: View {
    @ObservedObject var stage: StageController
    @ObservedObject var island: DisplayIsland
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let pitch = IslandGeometry.pitch
    @GestureState private var drag: (id: UUID, dx: CGFloat)?

    private func movement(_ app: ManagedApp, _ dx: CGFloat) -> Int {
        AppListEditor.dragOffset(from: app.order, count: stage.config.apps.count,
                                 translation: dx, pitch: Self.pitch)
    }

    private func displacement(_ app: ManagedApp) -> CGFloat {
        guard let drag, let source = stage.config.apps.first(where: { $0.id == drag.id }) else { return 0 }
        if source.id == app.id {
            let lower = -CGFloat(source.order) * Self.pitch
            let upper = CGFloat(stage.config.apps.count - 1 - source.order) * Self.pitch
            return min(upper, max(lower, drag.dx))
        }
        let target = source.order + movement(source, drag.dx)
        if source.order < app.order && app.order <= target { return -Self.pitch }
        if source.order > app.order && app.order >= target { return Self.pitch }
        return 0
    }

    private func reorder(_ app: ManagedApp) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .updating($drag) { value, state, _ in
                state = (app.id, value.translation.width)
            }
            .onEnded { value in
                let offset = movement(app, value.translation.width)
                if offset != 0 { stage.moveApp(app.id, by: offset) }
            }
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(stage.config.apps) { app in
                        let moving = drag?.id == app.id
                        let shift = displacement(app)
                        AppStripButton(stage: stage, app: app, expanded: false, horizontal: true,
                                       islandHeight: geometry.size.height, usesStatusDot: island.compact,
                                       islandExpanded: island.expanded)
                            .frame(width: Self.pitch)
                            .contentShape(Rectangle())
                            .highPriorityGesture(reorder(app))
                            .background(RoundedRectangle(cornerRadius: 8).fill(.cyan.opacity(moving ? 0.22 : 0)))
                            .offset(x: shift)
                            .zIndex(moving ? 1 : 0)
                            .animation(moving || reduceMotion ? nil : .easeOut(duration: 0.12), value: shift)
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 2)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: island.compact ? 16 : 0,
                                             bottomLeadingRadius: island.compact ? 16 : 11, style: .continuous))
            .offset(x: island.compact || island.expanded ? 0 : geometry.size.width)
        }
        .clipped()
    }
}
#endif
