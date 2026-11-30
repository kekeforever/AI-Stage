import Foundation

public enum SubprocessCapture {
    /// Drain stdout before `waitUntilExit`. A child that writes more than the OS pipe
    /// buffer (64 KB on macOS) otherwise blocks in `write` while the parent blocks in `wait`.
    public static func capture(executable: URL, arguments: [String]) -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return Data()
        }
        try? pipe.fileHandleForWriting.close()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    public static func captureString(executable: URL, arguments: [String]) -> String {
        let data = capture(executable: executable, arguments: arguments)
        return String(data: data, encoding: .utf8) ?? ""
    }
}
