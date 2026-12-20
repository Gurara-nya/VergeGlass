import Foundation
import Darwin

// MARK: - Thread-safe Socket Box for Immediate Cancellation

final class SocketBox: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32

    init(fd: Int32) {
        self.fd = fd
    }

    var rawFD: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return fd
    }

    func close() {
        lock.lock()
        let current = fd
        fd = -1
        lock.unlock()

        if current >= 0 {
            Darwin.shutdown(current, SHUT_RDWR)
            Darwin.close(current)
        }
    }

    deinit {
        close()
    }
}

// MARK: - HTTP Response Model

struct RawHTTPResponse: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data
}

// MARK: - Chunked Transfer Incremental Decoder

struct ChunkedStreamDecoder {
    private enum State {
        case readingSize
        case readingData(remaining: Int)
        case readingDataCRLF
        case finished
    }

    private var state: State = .readingSize
    private var buffer = Data()

    mutating func feed(_ incoming: Data) throws -> (decoded: Data, isFinished: Bool) {
        buffer.append(incoming)
        var output = Data()

        while true {
            switch state {
            case .readingSize:
                guard let crlfRange = buffer.range(of: Data([0x0D, 0x0A])) else {
                    return (output, false)
                }
                let sizeData = buffer.subdata(in: buffer.startIndex..<crlfRange.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<crlfRange.upperBound)

                guard let rawLine = String(data: sizeData, encoding: .ascii) else {
                    throw CoreClientError.invalidResponse("Invalid chunk size encoding")
                }
                let hexPart = rawLine.split(separator: ";", maxSplits: 1).first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard let chunkSize = Int(hexPart, radix: 16) else {
                    throw CoreClientError.invalidResponse("Malformed chunk size: \(hexPart)")
                }
                if chunkSize == 0 {
                    state = .finished
                    return (output, true)
                }
                state = .readingData(remaining: chunkSize)

            case .readingData(let remaining):
                if buffer.isEmpty {
                    return (output, false)
                }
                let take = min(remaining, buffer.count)
                output.append(buffer.prefix(take))
                buffer.removeFirst(take)
                let left = remaining - take
                if left == 0 {
                    state = .readingDataCRLF
                } else {
                    state = .readingData(remaining: left)
                    return (output, false)
                }

            case .readingDataCRLF:
                guard buffer.count >= 2 else {
                    return (output, false)
                }
                buffer.removeFirst(2)
                state = .readingSize

            case .finished:
                return (output, true)
            }
        }
    }
}

// MARK: - Low-level Unix Domain Socket HTTP/1.1 Transport

struct UnixSocketHTTPTransport: Sendable {
    let socketPath: String
    private static let ioQueue = DispatchQueue(
        label: "dev.vergeglass.unixsocket.io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    init(socketPath: String) {
        self.socketPath = socketPath
    }

    func send(
        method: String,
        path: String,
        body: Data? = nil,
        timeoutSeconds: Double = 8.0
    ) async throws -> RawHTTPResponse {
        let socketBox = try openSocket(timeoutSeconds: timeoutSeconds)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.ioQueue.async {
                    defer { socketBox.close() }
                    do {
                        let fd = socketBox.rawFD
                        guard fd >= 0 else {
                            throw CoreClientError.cancelled
                        }

                        try Self.writeRequest(
                            fd: fd,
                            method: method,
                            path: path,
                            body: body,
                            keepAlive: false
                        )

                        let response = try Self.readFullResponse(fd: fd)
                        continuation.resume(returning: response)
                    } catch {
                        if Task.isCancelled {
                            continuation.resume(throwing: CoreClientError.cancelled)
                        } else {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        } onCancel: {
            socketBox.close()
        }
    }

    func streamLines(path: String) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(512)) { continuation in
            let socketBox: SocketBox
            do {
                socketBox = try openSocket(timeoutSeconds: nil)
            } catch {
                continuation.finish(throwing: error)
                return
            }

            continuation.onTermination = { _ in
                socketBox.close()
            }

            Self.ioQueue.async {
                defer { socketBox.close() }
                do {
                    let fd = socketBox.rawFD
                    guard fd >= 0 else {
                        continuation.finish()
                        return
                    }

                    try Self.writeRequest(
                        fd: fd,
                        method: "GET",
                        path: path,
                        body: nil,
                        keepAlive: true
                    )

                    let (statusCode, headers, initialBody) = try Self.readResponseHeaders(fd: fd)
                    guard (200..<300).contains(statusCode) else {
                        let msg = String(data: initialBody, encoding: .utf8) ?? ""
                        throw CoreClientError.httpError(statusCode: statusCode, message: msg)
                    }

                    let isChunked = headers["transfer-encoding"]?.lowercased().contains("chunked") == true
                    var chunkDecoder = ChunkedStreamDecoder()
                    var lineBuffer = Data()

                    func processPayload(_ payload: Data) {
                        guard !payload.isEmpty else { return }
                        lineBuffer.append(payload)
                        while let nl = lineBuffer.firstIndex(of: 0x0A) {
                            let line = lineBuffer.subdata(in: lineBuffer.startIndex..<nl)
                            lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
                            let trimmed = line.last == 0x0D ? line.dropLast() : line[...]
                            if !trimmed.isEmpty {
                                continuation.yield(Data(trimmed))
                            }
                        }
                    }

                    if !initialBody.isEmpty {
                        if isChunked {
                            let (decoded, finished) = try chunkDecoder.feed(initialBody)
                            processPayload(decoded)
                            if finished {
                                continuation.finish()
                                return
                            }
                        } else {
                            processPayload(initialBody)
                        }
                    }

                    var readBuf = [UInt8](repeating: 0, count: 8192)
                    while true {
                        let currentFD = socketBox.rawFD
                        if currentFD < 0 { break }

                        let n = Darwin.read(currentFD, &readBuf, readBuf.count)
                        if n > 0 {
                            let chunk = Data(readBuf[0..<n])
                            if isChunked {
                                let (decoded, finished) = try chunkDecoder.feed(chunk)
                                processPayload(decoded)
                                if finished { break }
                            } else {
                                processPayload(chunk)
                            }
                        } else if n == 0 {
                            break
                        } else {
                            let err = errno
                            if err == EINTR { continue }
                            if socketBox.rawFD < 0 { break }
                            throw CoreClientError.connectionFailed(String(cString: strerror(err)))
                        }
                    }

                    if !lineBuffer.isEmpty {
                        continuation.yield(lineBuffer)
                    }
                    continuation.finish()
                } catch {
                    if socketBox.rawFD < 0 {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
        }
    }

    // MARK: - Socket Setup

    private func openSocket(timeoutSeconds: Double?) throws -> SocketBox {
        guard FileManager.default.fileExists(atPath: socketPath) else {
            throw CoreClientError.socketNotFound(socketPath)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw CoreClientError.connectionFailed("socket() failed: \(String(cString: strerror(errno)))")
        }

        var noSigPipe: Int32 = 1
        Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        if let timeoutSeconds {
            let secs = Int(timeoutSeconds)
            let usecs = Int32((timeoutSeconds - Double(secs)) * 1_000_000)
            var tv = timeval(tv_sec: secs, tv_usec: usecs)
            Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            Darwin.close(fd)
            throw CoreClientError.connectionFailed("Socket path too long")
        }

        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dest in
                for i in 0..<pathBytes.count {
                    dest[i] = pathBytes[i]
                }
            }
        }

        let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count + 1)
        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }

        guard connectRes == 0 else {
            let err = errno
            Darwin.close(fd)
            throw CoreClientError.connectionFailed(String(cString: strerror(err)))
        }

        return SocketBox(fd: fd)
    }

    // MARK: - HTTP Wire Helpers

    private static func writeRequest(
        fd: Int32,
        method: String,
        path: String,
        body: Data?,
        keepAlive: Bool
    ) throws {
        var headerLines = [
            "\(method) \(path) HTTP/1.1",
            "Host: localhost",
            "Accept: application/json",
            "User-Agent: VergeGlass/1.0"
        ]
        if let body, !body.isEmpty {
            headerLines.append("Content-Type: application/json")
            headerLines.append("Content-Length: \(body.count)")
        }
        headerLines.append(keepAlive ? "Connection: keep-alive" : "Connection: close")

        var payload = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        if let body, !body.isEmpty {
            payload.append(body)
        }

        try writeAll(fd: fd, data: payload)
    }

    private static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalSent = 0
            while totalSent < data.count {
                let n = Darwin.write(fd, base.advanced(by: totalSent), data.count - totalSent)
                if n > 0 {
                    totalSent += n
                } else if n < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK { throw CoreClientError.timeout }
                    throw CoreClientError.connectionFailed(String(cString: strerror(err)))
                } else {
                    throw CoreClientError.connectionFailed("Socket closed during write")
                }
            }
        }
    }

    private static func readResponseHeaders(fd: Int32) throws -> (statusCode: Int, headers: [String: String], remainder: Data) {
        var accumulated = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])

        while true {
            if let range = accumulated.range(of: delimiter) {
                let headerData = accumulated.subdata(in: accumulated.startIndex..<range.lowerBound)
                let remainder = accumulated.subdata(in: range.upperBound..<accumulated.endIndex)
                let (status, headers) = try parseHeaderBlock(headerData)
                return (status, headers, remainder)
            }

            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                accumulated.append(buf, count: n)
                if accumulated.count > 131_072 {
                    throw CoreClientError.invalidResponse("HTTP headers too large")
                }
            } else if n == 0 {
                throw CoreClientError.invalidResponse("Unexpected EOF while reading headers")
            } else {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK { throw CoreClientError.timeout }
                throw CoreClientError.connectionFailed(String(cString: strerror(err)))
            }
        }
    }

    private static func parseHeaderBlock(_ data: Data) throws -> (Int, [String: String]) {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            throw CoreClientError.invalidResponse("Header decoding failed")
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else {
            throw CoreClientError.invalidResponse("Empty HTTP status line")
        }
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, let statusCode = Int(parts[1]) else {
            throw CoreClientError.invalidResponse("Malformed HTTP status line: \(statusLine)")
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }
        return (statusCode, headers)
    }

    private static func readFullResponse(fd: Int32) throws -> RawHTTPResponse {
        let (statusCode, headers, initialBody) = try readResponseHeaders(fd: fd)

        if statusCode == 204 || statusCode == 304 {
            return RawHTTPResponse(statusCode: statusCode, headers: headers, body: Data())
        }

        let isChunked = headers["transfer-encoding"]?.lowercased().contains("chunked") == true
        var buf = [UInt8](repeating: 0, count: 16384)

        if isChunked {
            var decoder = ChunkedStreamDecoder()
            var decodedBody = Data()
            if !initialBody.isEmpty {
                let (decoded, finished) = try decoder.feed(initialBody)
                decodedBody.append(decoded)
                if finished {
                    return RawHTTPResponse(statusCode: statusCode, headers: headers, body: decodedBody)
                }
            }
            while true {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    let (decoded, finished) = try decoder.feed(Data(buf[0..<n]))
                    decodedBody.append(decoded)
                    if finished { break }
                } else if n == 0 {
                    break
                } else {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK { throw CoreClientError.timeout }
                    throw CoreClientError.connectionFailed(String(cString: strerror(err)))
                }
            }
            return RawHTTPResponse(statusCode: statusCode, headers: headers, body: decodedBody)
        }

        if let lenStr = headers["content-length"], let expectedLen = Int(lenStr) {
            var body = initialBody
            while body.count < expectedLen {
                let n = Darwin.read(fd, &buf, min(buf.count, expectedLen - body.count))
                if n > 0 {
                    body.append(buf, count: n)
                } else if n == 0 {
                    break
                } else {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK { throw CoreClientError.timeout }
                    throw CoreClientError.connectionFailed(String(cString: strerror(err)))
                }
            }
            return RawHTTPResponse(statusCode: statusCode, headers: headers, body: body)
        }

        var body = initialBody
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                body.append(buf, count: n)
            } else if n == 0 {
                break
            } else {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK { throw CoreClientError.timeout }
                throw CoreClientError.connectionFailed(String(cString: strerror(err)))
            }
        }
        return RawHTTPResponse(statusCode: statusCode, headers: headers, body: body)
    }
}
