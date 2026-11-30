#if os(macOS)
import AppKit
import Foundation
import AIStageCore

/// Rasterizes and caches crisp Retina 64×64px (32×32pt) application icons by bundle path.
final class IconRepository {
    private var pathCache: [String: NSImage] = [:]

    func icons(for apps: [ManagedApp]) -> [UUID: NSImage] {
        var mapped: [UUID: NSImage] = [:]
        let activePaths = Set(apps.map(\.path))
        pathCache = pathCache.filter { activePaths.contains($0.key) }
        for app in apps {
            mapped[app.id] = icon(forPath: app.path)
        }
        return mapped
    }

    func icon(forPath path: String) -> NSImage {
        if let cached = pathCache[path] {
            return cached
        }
        let source = NSWorkspace.shared.icon(forFile: path)
        let size = NSSize(width: 64, height: 64)
        let image = NSImage(size: size)
        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 128,
            pixelsHigh: 128,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) {
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSGraphicsContext.current?.imageInterpolation = .high
            source.draw(in: NSRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
            image.addRepresentation(rep)
        } else {
            image.lockFocus()
            source.draw(in: NSRect(origin: .zero, size: size))
            image.unlockFocus()
        }
        pathCache[path] = image
        return image
    }
}
#endif
