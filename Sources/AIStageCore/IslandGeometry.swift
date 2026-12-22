import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Coordinates are in AppKit points, including negative origins on secondary displays.
public struct IslandGeometry {
    public let grip: CGRect
    public let tray: CGRect
    public let compact: Bool
    /// The entire external strip shares one window so its midpoint stays fixed.
    public var expandedFrame: CGRect {
        let combined = tray.union(grip)
        return compact ? combined.offsetBy(dx: grip.midX - combined.midX, dy: 0) : combined
    }

    public static let pitch: CGFloat = 32

    public init(screen: CGRect, menuHeight: CGFloat, notch: CGRect?, count: Int) {
        compact = notch == nil
        if let notch {
            grip = CGRect(x: notch.minX - 18, y: screen.maxY - notch.height,
                          width: notch.width + 18, height: notch.height)
        } else {
            // Keep the capsule at the top even when the menu bar is hidden.
            let bar = menuHeight > 0 ? min(36, menuHeight) : 30
            let height = min(30, max(22, bar - 4))
            grip = CGRect(x: screen.midX - 30, y: screen.maxY - height - max(0, floor((bar - height) / 2)),
                          width: 60, height: height)
        }
        let width = min(max(48, grip.minX - screen.minX - 156), CGFloat(max(1, count)) * Self.pitch + 10)
        tray = CGRect(x: grip.minX - width, y: grip.minY, width: width, height: grip.height)
    }
}
