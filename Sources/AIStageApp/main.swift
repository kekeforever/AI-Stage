#if os(macOS)
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let stage = StageController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        stage.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stage.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        stage.showStrip()
        if !flag {
            stage.openOverview()
        }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}

private let appDelegate = AppDelegate()
let application = NSApplication.shared
application.setActivationPolicy(.regular)
application.delegate = appDelegate
application.run()
#else
import Foundation

FileHandle.standardError.write(Data("AI Stage 仅支持 macOS 14 及以上。\n".utf8))
exit(1)
#endif
