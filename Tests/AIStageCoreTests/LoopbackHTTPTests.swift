import Foundation
import Testing
@testable import AIStageCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@Suite("Loopback HTTP")
struct LoopbackHTTPTests {
    @Test func delayedBytesOnANonBlockingSocketAreNotTreatedAsABadRequest() throws {
        var ends = [Int32](repeating: 0, count: 2)
        #expect(makePair(&ends))
        defer {
            _ = close(ends[0])
            _ = close(ends[1])
        }
        let flags = fcntl(ends[0], F_GETFL, 0)
        _ = fcntl(ends[0], F_SETFL, flags | O_NONBLOCK)
        #expect(LoopbackHTTP.isNonBlocking(ends[0]))
        let writer = ends[1]
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.2)
            let payload = Data("GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
            payload.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = write(writer, base, payload.count)
            }
        }
        let request = LoopbackHTTP.readRequest(fd: ends[0], pollTimeoutMs: 500, maxPolls: 4)
        #expect(request?.method == "GET")
        #expect(request?.path == "/health")
    }

    @Test func clearingNonBlockingStopsTheInheritedFlag() {
        var ends = [Int32](repeating: 0, count: 2)
        #expect(makePair(&ends))
        defer {
            _ = close(ends[0])
            _ = close(ends[1])
        }
        let flags = fcntl(ends[0], F_GETFL, 0)
        _ = fcntl(ends[0], F_SETFL, flags | O_NONBLOCK)
        LoopbackHTTP.clearNonBlocking(ends[0])
        #expect(!LoopbackHTTP.isNonBlocking(ends[0]))
    }

    @Test func concurrentRequestsStaySuccessfulWhileAHandlerIsSlow() throws {
        let server = LoopbackHTTPServer()
        server.handler = { method, path, _ in
            if path == "/slow" {
                Thread.sleep(forTimeInterval: 0.25)
            }
            let body = Data("{\"ok\":true,\"path\":\"\(path)\"}".utf8)
            return (method == "GET" ? 200 : 200, body)
        }
        let port = try server.start(port: 0)
        defer { server.stop() }
        let started = Date()
        let group = DispatchGroup()
        let box = ResultBox()
        for _ in 0..<8 {
            group.enter()
            Thread.detachNewThread {
                let result = httpGet(port: port, path: "/slow")
                box.add(status: result.status, body: result.body)
                group.leave()
            }
        }
        let finished = group.wait(timeout: .now() + 3)
        #expect(finished == .success)
        #expect(box.codes.count == 8)
        #expect(box.codes.allSatisfy { $0 == 200 })
        #expect(box.bodies.allSatisfy { $0.contains("\"ok\":true") })
        #expect(Date().timeIntervalSince(started) < 1.2)
    }
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var codes: [Int] = []
    private(set) var bodies: [String] = []

    func add(status: Int, body: String) {
        lock.lock()
        codes.append(status)
        bodies.append(body)
        lock.unlock()
    }
}

private func makePair(_ ends: inout [Int32]) -> Bool {
    ends.withUnsafeMutableBufferPointer { buffer in
        guard let base = buffer.baseAddress else { return false }
        #if canImport(Darwin)
        return socketpair(AF_UNIX, SOCK_STREAM, 0, base) == 0
        #else
        return socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, base) == 0
        #endif
    }
}

private func httpGet(port: UInt16, path: String) -> (status: Int, body: String) {
    #if canImport(Darwin)
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    #else
    let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    #endif
    guard fd >= 0 else { return (0, "") }
    defer { _ = close(fd) }
    var addr = sockaddr_in()
    #if canImport(Darwin)
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    #endif
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    _ = withUnsafeMutablePointer(to: &addr.sin_addr) { inet_pton(AF_INET, "127.0.0.1", $0) }
    let connected = withUnsafePointer(to: &addr) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
            connect(fd, rebound, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    if connected != 0 { return (0, "") }
    let request = Data("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)
    request.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        _ = write(fd, base, request.count)
    }
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 2048)
    while true {
        let size = chunk.count
        let count = chunk.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return read(fd, base, size)
        }
        if count <= 0 { break }
        buffer.append(contentsOf: chunk.prefix(count))
    }
    let text = String(data: buffer, encoding: .utf8) ?? ""
    let status = Int(text.split(separator: " ").dropFirst().first ?? "0") ?? 0
    let body = text.split(separator: "\r\n\r\n", maxSplits: 1, omittingEmptySubsequences: false).last.map(String.init) ?? ""
    return (status, body)
}
