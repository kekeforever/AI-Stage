import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Testing
import AIStageCore

@Suite("WorkspaceGeometry")
struct WorkspaceGeometryTests {
    @Test func leftSidebarGluesStripToWorkspace() {
        let workspace = Rect(x: 200, y: 100, width: 1000, height: 700)
        let compact = WorkspaceGeometry.frames(workspace: workspace, layout: .leftSidebar, sidebarExpanded: false)
        expectClose(compact.strip.width, 64)
        expectClose(compact.strip.maxX, workspace.x - WorkspaceGeometry.seamGap)
        expectClose(compact.strip.y, workspace.y)
        expectClose(compact.strip.height, workspace.height)
        expectRect(compact.union, Rect(x: 128, y: 100, width: 1072, height: 700))

        let expanded = WorkspaceGeometry.frames(workspace: workspace, layout: .leftSidebar, sidebarExpanded: true)
        expectClose(expanded.strip.width, 200)
        expectRect(expanded.union, Rect(x: -8, y: 100, width: 1208, height: 700))
    }

    @Test func splitFramesDivideWorkspaceCleanlyWithSeamGap() {
        let workspace = Rect(x: 200, y: 100, width: 1208, height: 760)
        let split = WorkspaceGeometry.splitFrames(in: workspace)
        expectRect(split.primary, Rect(x: 200, y: 100, width: 600, height: 760))
        expectRect(split.secondary, Rect(x: 808, y: 100, width: 600, height: 760))
        expectClose(split.secondary.x - split.primary.maxX, WorkspaceGeometry.seamGap)
    }

    @Test func topStripSitsAboveWorkspace() {
        let workspace = Rect(x: 80, y: 120, width: 900, height: 600)
        let frames = WorkspaceGeometry.frames(workspace: workspace, layout: .topTabStrip, sidebarExpanded: true)
        expectClose(frames.strip.height, 56)
        expectClose(frames.strip.maxY, workspace.y - WorkspaceGeometry.seamGap)
        expectClose(frames.strip.x, workspace.x)
        expectClose(frames.strip.width, workspace.width)
        expectRect(frames.union, Rect(x: 80, y: 56, width: 900, height: 664))
    }

    @Test func clampPullsUnionBackOnScreenAndShrinksOversized() {
        let screen = Rect(x: 0, y: 0, width: 1440, height: 900)
        let clamped = WorkspaceGeometry.clamped(
            workspace: Rect(x: -100, y: 100, width: 1000, height: 700),
            to: screen,
            layout: .leftSidebar,
            sidebarExpanded: true
        )
        expectRect(clamped, Rect(x: 208, y: 100, width: 1000, height: 700))

        let oversized = WorkspaceGeometry.clamped(
            workspace: Rect(x: 0, y: 0, width: 2000, height: 700),
            to: screen,
            layout: .leftSidebar,
            sidebarExpanded: true
        )
        expectRect(oversized, Rect(x: 208, y: 0, width: 1232, height: 700))
    }

    @Test func fittedDefaultCentersUnion() {
        let screen = Rect(x: 0, y: 0, width: 1440, height: 900)
        let workspace = WorkspaceGeometry.fittedDefault(on: screen, layout: .leftSidebar, sidebarExpanded: true)
        expectRect(workspace, Rect(x: 234, y: 40, width: 1180, height: 820))
        let top = WorkspaceGeometry.fittedDefault(on: screen, layout: .topTabStrip, sidebarExpanded: true)
        expectRect(top, Rect(x: 130, y: 88, width: 1180, height: 788))
    }

    @Test func presetsLeaveASeamAndStayOnScreen() {
        let screens = [
            Rect(x: 0, y: 0, width: 1440, height: 900),
            Rect(x: 0, y: 0, width: 1920, height: 1080),
            Rect(x: 0, y: 0, width: 3440, height: 1440),
            Rect(x: 100, y: 40, width: 1920, height: 1080)
        ]
        let layouts: [(DockLayout, Bool)] = [
            (.leftSidebar, true),
            (.leftSidebar, false),
            (.topTabStrip, true),
            (.topTabStrip, false)
        ]
        for screen in screens {
            for preset in WorkspacePreset.allCases {
                for item in layouts {
                    let workspace = WorkspaceGeometry.rect(for: preset, on: screen, layout: item.0, sidebarExpanded: item.1)
                    let frames = WorkspaceGeometry.frames(workspace: workspace, layout: item.0, sidebarExpanded: item.1)
                    #expect(!overlaps(frames.strip, frames.workspace))
                    #expect(frames.union.x >= screen.x - 0.01)
                    #expect(frames.union.y >= screen.y - 0.01)
                    #expect(frames.union.maxX <= screen.maxX + 0.01)
                    #expect(frames.union.maxY <= screen.maxY + 0.01)
                }
            }
        }
    }

    @Test func quartzAppKitRoundTrip() {
        let mapping = ScreenMapping(primaryHeight: 1000)
        let quartz = Rect(x: 0, y: 0, width: 100, height: 50)
        let appKit = mapping.quartzToAppKit(quartz)
        expectRect(appKit, Rect(x: 0, y: 950, width: 100, height: 50))
        expectRect(mapping.appKitToQuartz(appKit), quartz)
    }

    private func overlaps(_ a: Rect, _ b: Rect) -> Bool {
        a.x < b.maxX - 0.01 && b.x < a.maxX - 0.01 && a.y < b.maxY - 0.01 && b.y < a.maxY - 0.01
    }
}

@Test func islandOverlaysWorkspaceWithoutReservingSpace() throws {
    var config = StageConfig.factory()
    config.layout = .island
    let restored = try ConfigStore.decode(ConfigStore.encode(config)).config
    #expect(restored.layout == .island)
    let screen = Rect(x: 0, y: 33, width: 1512, height: 903)
    let workspace = WorkspaceGeometry.clamped(workspace: screen, to: screen, layout: .island, sidebarExpanded: true)
    #expect(workspace == screen)
    let frames = WorkspaceGeometry.frames(workspace: workspace, layout: .island, sidebarExpanded: false)
    #expect(frames.union == screen)
}

@Test func islandsFollowEachDisplayMenuBar() {
    let monitor = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let external = IslandGeometry(screen: monitor, menuHeight: 30, notch: nil, count: 10)
    #expect(external.compact)
    #expect(external.grip == CGRect(x: 930, y: 1052, width: 60, height: 26))
    #expect(external.expandedFrame == CGRect(x: 765, y: 1052, width: 390, height: 26))
    for count in [1, 8, 10, 50] {
        let geometry = IslandGeometry(screen: monitor, menuHeight: 30, notch: nil, count: count)
        #expect(geometry.expandedFrame.midX == monitor.midX)
        #expect(geometry.expandedFrame.midY == geometry.grip.midY)
    }
    let laptop = CGRect(x: -1512, y: 49, width: 1512, height: 982)
    let notch = CGRect(x: -848.5, y: 999, width: 185, height: 32)
    let builtin = IslandGeometry(screen: laptop, menuHeight: 32, notch: notch, count: 10)
    #expect(!builtin.compact)
    #expect(builtin.grip.minX == notch.minX - 18)
    #expect(builtin.tray.maxX == builtin.grip.minX)
    #expect(builtin.tray.maxY == laptop.maxY)
    let hidden = IslandGeometry(screen: laptop, menuHeight: 0, notch: nil, count: 60)
    #expect(hidden.grip.midX == laptop.midX)
    #expect(hidden.expandedFrame.midX == laptop.midX)
    #expect(hidden.tray.minX >= laptop.minX + 156)
    #expect(laptop.contains(hidden.grip))
}
