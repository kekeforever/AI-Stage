import Foundation
#if canImport(Darwin)
import Darwin
private let socketClose = Darwin.close
private let socketRead = Darwin.read
private let socketWrite = Darwin.write
private let socketBind = Darwin.bind
private let socketListen = Darwin.listen
private let socketAccept = Darwin.accept
private let socketShutdown = Darwin.shutdown
#else
import Glibc
private let socketClose = Glibc.close
private let socketRead = Glibc.read
private let socketWrite = Glibc.write
private let socketBind = Glibc.bind
private let socketListen = Glibc.listen
private let socketAccept = Glibc.accept
private let socketShutdown = Glibc.shutdown
#endif

public enum LoopbackHTTP {
    /// Accepted sockets inherit O_NONBLOCK from the listening socket. A read that then
    /// returns EAGAIN is not the end of the request.
    public static func clearNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }
    }

    public static func isNonBlocking(_ fd: Int32) -> Bool {
        let flags = fcntl(fd, F_GETFL, 0)
        return flags >= 0 && (flags & O_NONBLOCK) != 0
    }

    public static func readRequest(
        fd: Int32,
        maxBytes: Int = 1_000_000,
        pollTimeoutMs: Int32 = 1500,
        maxPolls: Int = 4
    ) -> (method: String, path: String, body: Data)? {
        var buffer = Data()
        var polls = 0
        while buffer.count < maxBytes {
            let chunk = readSome(fd, max: 8192, pollTimeoutMs: pollTimeoutMs, pollsLeft: &polls, maxPolls: maxPolls)
            if chunk == nil { return nil }
            if chunk!.isEmpty { break }
            buffer.append(chunk!)
            guard let marker = buffer.range(of: Data("\r\n\r\n".utf8)) else { continue }
            let headerData = buffer.subdata(in: 0..<marker.lowerBound)
            guard let header = String(data: headerData, encoding: .utf8) else { return nil }
            let length = contentLength(header)
            var body = buffer.subdata(in: marker.upperBound..<buffer.endIndex)
            while body.count < length && body.count < maxBytes {
                guard let more = readSome(fd, max: 8192, pollTimeoutMs: pollTimeoutMs, pollsLeft: &polls, maxPolls: maxPolls) else {
                    return nil
                }
                if more.isEmpty { break }
                body.append(more)
            }
            if body.count > length { body = body.prefix(length) }
            guard let first = header.split(separator: "\r\n", omittingEmptySubsequences: false).first else { return nil }
            let fields = first.split(separator: " ")
            guard fields.count >= 2 else { return nil }
            return (String(fields[0]), String(fields[1]), Data(body))
        }
        return nil
    }

    private static func readSome(
        _ fd: Int32,
        max: Int,
        pollTimeoutMs: Int32,
        pollsLeft: inout Int,
        maxPolls: Int
    ) -> Data? {
        var chunk = [UInt8](repeating: 0, count: max)
        while true {
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return socketRead(fd, base, max)
            }
            if count > 0 {
                return Data(chunk.prefix(count))
            }
            if count == 0 { return Data() }
            let error = errno
            if error == EINTR { continue }
            if error == EAGAIN || error == EWOULDBLOCK {
                pollsLeft += 1
                if pollsLeft > maxPolls { return nil }
                var polled = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&polled, 1, pollTimeoutMs)
                if ready < 0 && errno == EINTR { continue }
                if ready <= 0 { continue }
                continue
            }
            return nil
        }
    }

    public static func contentLength(_ header: String) -> Int {
        for line in header.split(separator: "\r\n") where line.lowercased().hasPrefix("content-length:") {
            let value = line.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? ""
            return Int(value) ?? 0
        }
        return 0
    }
}

public final class LoopbackHTTPServer {
    public var handler: ((String, String, Data) -> (Int, Data))?
    private let clientQueue = DispatchQueue(label: "ai-stage.loopback-clients", attributes: .concurrent)
    private var listenFD: Int32 = -1
    private var stopped = false
    private let lock = NSLock()

    public init() {}

    @discardableResult
    public func start(port: UInt16) throws -> UInt16 {
        #if !canImport(Darwin)
        signal(SIGPIPE, SIG_IGN)
        #endif
        #if canImport(Darwin)
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let sock = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard sock >= 0 else { throw POSIXError(.EIO) }
        var reuse: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let converted = withUnsafeMutablePointer(to: &addr.sin_addr) { pointer in
            inet_pton(AF_INET, "127.0.0.1", pointer)
        }
        guard converted == 1 else {
            socketClose(sock)
            throw POSIXError(.EIO)
        }
        let bound = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                socketBind(sock, rebound, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, socketListen(sock, 64) == 0 else {
            socketClose(sock)
            throw POSIXError(.EADDRINUSE)
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        var boundAddr = sockaddr_in()
        let named = withUnsafeMutablePointer(to: &boundAddr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                getsockname(sock, rebound, &length)
            }
        }
        let actual = named == 0 ? UInt16(bigEndian: boundAddr.sin_port) : port
        let flags = fcntl(sock, F_GETFL, 0)
        _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)
        lock.lock()
        stopped = false
        listenFD = sock
        lock.unlock()
        let thread = Thread { [weak self] in
            while let self {
                self.lock.lock()
                let listening = self.listenFD
                let shouldStop = self.stopped
                self.lock.unlock()
                if shouldStop || listening < 0 { return }
                self.acceptPending()
                var polled = pollfd(fd: listening, events: Int16(POLLIN), revents: 0)
                _ = poll(&polled, 1, 200)
            }
        }
        thread.start()
        return actual
    }

    public func stop() {
        lock.lock()
        stopped = true
        let current = listenFD
        listenFD = -1
        lock.unlock()
        if current >= 0 {
            _ = socketShutdown(current, Int32(SHUT_RDWR))
            _ = socketClose(current)
        }
    }

    private func acceptPending() {
        while true {
            lock.lock()
            let listening = listenFD
            lock.unlock()
            if listening < 0 { return }
            var addr = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                    socketAccept(listening, rebound, &length)
                }
            }
            if client < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { return }
                return
            }
            LoopbackHTTP.clearNonBlocking(client)
            #if canImport(Darwin)
            var nosig: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
            #endif
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            clientQueue.async { [weak self] in
                self?.serve(client)
            }
        }
    }

    private func serve(_ client: Int32) {
        defer { socketClose(client) }
        guard let request = LoopbackHTTP.readRequest(fd: client), let handler else {
            writeAll(client, response(400, Data("{}".utf8)))
            return
        }
        let (status, body) = handler(request.method, request.path, request.body)
        writeAll(client, response(status, body))
    }

    private func response(_ status: Int, _ body: Data) -> Data {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 409: reason = "Conflict"
        default: reason = "Error"
        }
        let header = "HTTP/1.0 \(status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var data = Data(header.utf8)
        data.append(body)
        return data
    }

    private func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            guard var pointer = raw.baseAddress else { return }
            var left = data.count
            while left > 0 {
                let wrote = socketWrite(fd, pointer, left)
                if wrote < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) { continue }
                if wrote <= 0 { return }
                left -= wrote
                pointer = pointer.advanced(by: wrote)
            }
        }
    }
}
