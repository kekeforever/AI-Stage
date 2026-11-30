import Foundation
import Testing
import AIStageCore

@Suite("SubprocessCapture")
struct SubprocessCaptureTests {
    @Test func readsMoreThanThePipeBufferWithoutDeadlocking() throws {
        let candidates = ["/bin/dd", "/usr/bin/dd"]
        let path = try #require(candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }))
        let data = SubprocessCapture.capture(
            executable: URL(fileURLWithPath: path),
            arguments: ["if=/dev/zero", "bs=1024", "count=120"]
        )
        #expect(data.count >= 120 * 1024)
    }
}
