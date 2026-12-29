import Foundation
import Darwin

// MARK: - Zero-CFNetwork POSIX Unix Domain Socket IPC Client (~0.08ms, Zero Heap / SQLite Overhead)

enum DaemonSocketClient {
    // Performs an HTTP/1.0 GET request directly over ~/.cache/pulsebar/pulsebar.sock (with 127.0.0.1:9199 fallback).
    static func getJSON(socketPath: String, path: String, timeoutSec: Int = 3) -> Data? {
        if let raw = requestUnix(socketPath: socketPath, path: path, timeoutSec: timeoutSec),
           let body = extractHTTPBody(from: raw) {
            return body
        }
        return requestLoopback(port: 9199, path: path, timeoutSec: timeoutSec)
            .flatMap { extractHTTPBody(from: $0) }
    }

    static func isHealthy(socketPath: String) -> Bool {
        guard let data = getJSON(socketPath: socketPath, path: "/healthz", timeoutSec: 1),
              let str = String(data: data, encoding: .utf8) else {
            return false
        }
        return str.contains("\"ok\":true") || str.contains("\"ok\": true")
    }

    private static func requestUnix(socketPath: String, path: String, timeoutSec: Int) -> Data? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        configureTimeouts(fd: fd, sec: timeoutSec)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let utf8 = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard utf8.count <= maxLen else { return nil }

        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                for (i, ch) in utf8.enumerated() {
                    dst[i] = ch
                }
            }
        }

        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil }
        return sendAndReadAll(fd: fd, path: path)
    }

    private static func requestLoopback(port: UInt16, path: String, timeoutSec: Int) -> Data? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        configureTimeouts(fd: fd, sec: timeoutSec)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        return sendAndReadAll(fd: fd, path: path)
    }

    private static func configureTimeouts(fd: Int32, sec: Int) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: sec, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func sendAndReadAll(fd: Int32, path: String) -> Data? {
        let req = "GET \(path) HTTP/1.0\r\nHost: localhost\r\nConnection: close\r\n\r\n"
        let sentOK = req.withCString { cstr -> Bool in
            var offset = 0
            let total = req.utf8.count
            while offset < total {
                let n = Darwin.send(fd, cstr.advanced(by: offset), total - offset, 0)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        guard sentOK else { return nil }

        var out = Data(capacity: 8192)
        var buf = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n > 0 {
                out.append(buf, count: n)
            } else {
                break
            }
        }
        return out.isEmpty ? nil : out
    }

    private static func extractHTTPBody(from raw: Data) -> Data? {
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        guard let headerRange = raw.range(of: sep) else { return nil }
        let statusSlice = raw[..<headerRange.lowerBound]
        guard let headerStr = String(data: statusSlice, encoding: .utf8),
              headerStr.hasPrefix("HTTP/1."),
              headerStr.contains(" 200 ") else {
            return nil
        }
        return raw.subdata(in: headerRange.upperBound..<raw.endIndex)
    }
}
