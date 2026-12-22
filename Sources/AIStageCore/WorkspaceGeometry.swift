import Foundation

public enum SidebarMetrics {
    public static let compactWidth: Double = 64
    public static let expandedWidth: Double = 200
    public static let topStripHeight: Double = 56
    public static let minWorkspaceWidth: Double = 480
    public static let minWorkspaceHeight: Double = 360
    public static let preferredWorkspaceWidth: Double = 1180
    public static let preferredWorkspaceHeight: Double = 820
    public static let fitMargin: Double = 24
}

public enum WorkspacePreset: String, CaseIterable, Sendable {
    case balanced
    case fillScreen
    case compact

    public var title: String {
        switch self {
        case .balanced: return "自动适配比例"
        case .fillScreen: return "铺满工作区"
        case .compact: return "紧凑居中"
        }
    }

    public var menuTitle: String {
        switch self {
        case .balanced: return "自动适配比例（推荐）"
        case .fillScreen: return "铺满工作区"
        case .compact: return "紧凑居中"
        }
    }
}

public enum WorkspaceGeometry {
    /// Clear gap between the strip window and the managed app window.
    public static let seamGap: Double = 8
    /// Outer inset used by the fill-screen preset.
    public static let outerMargin: Double = 8
    public static let balancedHeightRatio: Double = 0.88
    public static let compactHeightRatio: Double = 0.74
    public static let balancedAspect: Double = 16.0 / 10.0
    public static let compactAspect: Double = 4.0 / 3.0
    /// Chat columns stop feeling comfortable past this width on ultrawide displays.
    public static let ultrawideWidthCap: Double = 1728
    public static let ultrawideScreenWidth: Double = 2560

    public static func sidebarWidth(expanded: Bool) -> Double {
        expanded ? SidebarMetrics.expandedWidth : SidebarMetrics.compactWidth
    }

    public static func frames(workspace: Rect, layout: DockLayout, sidebarExpanded: Bool) -> LayoutFrames {
        switch layout {
        case .island:
            // The island overlays the display independently of the managed windows.
            return LayoutFrames(strip: Rect(x: workspace.x, y: workspace.y, width: 0, height: 0),
                                workspace: workspace, union: workspace)
        case .leftSidebar:
            let width = sidebarWidth(expanded: sidebarExpanded)
            let strip = Rect(
                x: workspace.x - width - seamGap,
                y: workspace.y,
                width: width,
                height: workspace.height
            )
            let union = Rect(
                x: strip.x,
                y: workspace.y,
                width: width + seamGap + workspace.width,
                height: workspace.height
            )
            return LayoutFrames(strip: strip, workspace: workspace, union: union)
        case .topTabStrip:
            let height = SidebarMetrics.topStripHeight
            let strip = Rect(
                x: workspace.x,
                y: workspace.y - height - seamGap,
                width: workspace.width,
                height: height
            )
            let union = Rect(
                x: workspace.x,
                y: strip.y,
                width: workspace.width,
                height: height + seamGap + workspace.height
            )
            return LayoutFrames(strip: strip, workspace: workspace, union: union)
        }
    }

    /// Divides `workspace` into two equal side-by-side panes separated by `seamGap` for Split Stage mode.
    public static func splitFrames(in workspace: Rect) -> SplitFrames {
        let paneWidth = max(200, (workspace.width - seamGap) / 2)
        let primary = Rect(
            x: workspace.x,
            y: workspace.y,
            width: paneWidth,
            height: workspace.height
        )
        let secondary = Rect(
            x: workspace.x + paneWidth + seamGap,
            y: workspace.y,
            width: max(200, workspace.width - paneWidth - seamGap),
            height: workspace.height
        )
        return SplitFrames(primary: primary, secondary: secondary)
    }

    /// Rebuilds the app window from a strip the user dragged, keeping the app's size.
    public static func workspace(
        matching strip: Rect,
        layout: DockLayout,
        sidebarExpanded _: Bool,
        workspaceSize: Rect
    ) -> Rect {
        switch layout {
        case .island:
            return workspaceSize
        case .leftSidebar:
            return Rect(x: strip.maxX + seamGap, y: strip.y, width: workspaceSize.width, height: strip.height)
        case .topTabStrip:
            return Rect(x: strip.x, y: strip.maxY + seamGap, width: strip.width, height: workspaceSize.height)
        }
    }

    /// App-window rectangle for a preset. The strip sits beside it, separated by `seamGap`, and the pair stays inside `screen`.
    public static func rect(
        for preset: WorkspacePreset,
        on screen: Rect,
        layout: DockLayout,
        sidebarExpanded: Bool
    ) -> Rect {
        let proposed: Rect
        switch preset {
        case .balanced:
            proposed = proportional(
                on: screen,
                layout: layout,
                sidebarExpanded: sidebarExpanded,
                heightRatio: balancedHeightRatio,
                aspect: balancedAspect,
                widthFraction: 0.88,
                comfortCap: screen.width >= ultrawideScreenWidth ? ultrawideWidthCap : nil
            )
        case .compact:
            proposed = proportional(
                on: screen,
                layout: layout,
                sidebarExpanded: sidebarExpanded,
                heightRatio: compactHeightRatio,
                aspect: compactAspect,
                widthFraction: 1,
                comfortCap: nil
            )
        case .fillScreen:
            proposed = filled(on: screen, layout: layout, sidebarExpanded: sidebarExpanded)
        }
        return clamped(workspace: proposed, to: screen, layout: layout, sidebarExpanded: sidebarExpanded)
    }

    public static func translating(_ workspace: Rect, dx: Double, dy: Double) -> Rect {
        workspace.translated(dx: dx, dy: dy)
    }

    /// Fits a preferred workspace on `screen` (Quartz visible frame) and centers the strip + workspace union.
    public static func fittedDefault(on screen: Rect, layout: DockLayout, sidebarExpanded: Bool) -> Rect {
        let stripW = reservedWidth(layout: layout, sidebarExpanded: sidebarExpanded)
        let stripH = reservedHeight(layout: layout)
        let maxW = max(120, screen.width - stripW - SidebarMetrics.fitMargin * 2)
        let maxH = max(120, screen.height - stripH - SidebarMetrics.fitMargin * 2)
        let width = min(SidebarMetrics.preferredWorkspaceWidth, maxW)
        let height = min(SidebarMetrics.preferredWorkspaceHeight, maxH)
        let unionW = width + stripW
        let unionH = height + stripH
        let unionX = screen.x + (screen.width - unionW) / 2
        let unionY = screen.y + (screen.height - unionH) / 2
        switch layout {
        case .leftSidebar:
            return Rect(x: unionX + stripW, y: unionY, width: width, height: height)
        case .topTabStrip, .island:
            return Rect(x: unionX, y: unionY + stripH, width: width, height: height)
        }
    }

    /// Keeps the strip and the shared workspace inside `screen`. Shrinks the workspace when the union cannot fit.
    public static func clamped(
        workspace: Rect,
        to screen: Rect,
        layout: DockLayout,
        sidebarExpanded: Bool
    ) -> Rect {
        let stripW = reservedWidth(layout: layout, sidebarExpanded: sidebarExpanded)
        let stripH = reservedHeight(layout: layout)
        let availableW = max(1, screen.width - stripW)
        let availableH = max(1, screen.height - stripH)
        var workspace = workspace
        let minW = min(SidebarMetrics.minWorkspaceWidth, availableW)
        let minH = min(SidebarMetrics.minWorkspaceHeight, availableH)
        workspace.width = min(max(workspace.width, minW), availableW)
        workspace.height = min(max(workspace.height, minH), availableH)

        var union = frames(workspace: workspace, layout: layout, sidebarExpanded: sidebarExpanded).union
        if union.maxX > screen.maxX {
            workspace.x -= union.maxX - screen.maxX
        }
        if union.maxY > screen.maxY {
            workspace.y -= union.maxY - screen.maxY
        }
        union = frames(workspace: workspace, layout: layout, sidebarExpanded: sidebarExpanded).union
        if union.x < screen.x {
            workspace.x += screen.x - union.x
        }
        if union.y < screen.y {
            workspace.y += screen.y - union.y
        }
        return workspace
    }

    private static func reservedWidth(layout: DockLayout, sidebarExpanded: Bool) -> Double {
        layout == .leftSidebar ? sidebarWidth(expanded: sidebarExpanded) + seamGap : 0
    }

    private static func reservedHeight(layout: DockLayout) -> Double {
        layout == .topTabStrip ? SidebarMetrics.topStripHeight + seamGap : 0
    }

    private static func proportional(
        on screen: Rect,
        layout: DockLayout,
        sidebarExpanded: Bool,
        heightRatio: Double,
        aspect: Double,
        widthFraction: Double,
        comfortCap: Double?
    ) -> Rect {
        let reserveW = reservedWidth(layout: layout, sidebarExpanded: sidebarExpanded)
        let reserveH = reservedHeight(layout: layout)
        let roomW = max(1, screen.width - reserveW)
        let roomH = max(1, screen.height - reserveH)
        let height = min(max(1, screen.height * heightRatio), roomH)
        var width = min(height * aspect, roomW * widthFraction, roomW)
        if let comfortCap {
            width = min(width, comfortCap)
        }
        width = min(max(width, 1), roomW)
        let unionW = width + reserveW
        let unionH = height + reserveH
        let unionX = screen.x + (screen.width - unionW) / 2
        let unionY = screen.y + (screen.height - unionH) / 2
        return Rect(x: unionX + reserveW, y: unionY + reserveH, width: width, height: height)
    }

    private static func filled(on screen: Rect, layout: DockLayout, sidebarExpanded: Bool) -> Rect {
        let reserveW = reservedWidth(layout: layout, sidebarExpanded: sidebarExpanded)
        let reserveH = reservedHeight(layout: layout)
        let width = max(1, screen.width - outerMargin * 2 - reserveW)
        let height = max(1, screen.height - outerMargin * 2 - reserveH)
        return Rect(
            x: screen.x + outerMargin + reserveW,
            y: screen.y + outerMargin + reserveH,
            width: width,
            height: height
        )
    }
}

public struct ScreenMapping: Equatable, Sendable {
    /// Height of the primary display. Quartz's origin is that display's top-left;
    /// AppKit's origin is its bottom-left. The same formula converts both ways.
    public var primaryHeight: Double

    public init(primaryHeight: Double) {
        self.primaryHeight = primaryHeight
    }

    public func quartzToAppKit(_ rect: Rect) -> Rect {
        Rect(
            x: rect.x,
            y: primaryHeight - rect.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    public func appKitToQuartz(_ rect: Rect) -> Rect {
        quartzToAppKit(rect)
    }
}
