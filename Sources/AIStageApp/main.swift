#if os(macOS)
import AppKit
import AIStageCore

if CommandLine.arguments.contains("--self-test") {
    let clients = GuiClientCatalog.bundled()
    let embedded = GuiClientCatalog.embedded()
    let config = ConfigStore.load(
        from: ConfigStore.fileURL(home: FileManager.default.homeDirectoryForCurrentUser)
    )
    if clients.isEmpty || embedded.isEmpty || config.config.schemaVersion != StageConfig.currentSchema {
        FileHandle.standardError.write(Data("启动自检失败：客户端目录或配置没有加载出来。\n".utf8))
        exit(1)
    }
    exit(0)
}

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
