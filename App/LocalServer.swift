import Foundation
import Network

/// A tiny static file server bound to the loopback interface only.
/// WKWebView needs a real http://localhost origin so that ES modules, wasm streaming,
/// workers, AudioWorklet and OPFS/IndexedDB storage all work (file:// can't do that).
final class LocalServer {
    private let root: URL
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "effectcraft.localserver")

    init(root: URL) { self.root = root.standardizedFileURL }

    var isRunning: Bool { listener?.state == .ready }

    /// Tries `preferred` first so the web origin (and the projects saved under it) stays the
    /// same between launches. Falls back to any free port.
    @discardableResult
    func start(preferred: UInt16) -> UInt16? {
        listener?.cancel()
        listener = nil
        if let p = tryListen(port: NWEndpoint.Port(rawValue: preferred)) { return p }
        return tryListen(port: nil)
    }

    private func tryListen(port: NWEndpoint.Port?) -> UInt16? {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        let l: NWListener
        do {
            if let port = port {
                l = try NWListener(using: params, on: port)
            } else {
                l = try NWListener(using: params)
            }
        } catch {
            return nil
        }
        let sem = DispatchSemaphore(value: 0)
        var ready = false
        l.stateUpdateHandler = { state in
            switch state {
            case .ready: ready = true; sem.signal()
            case .failed, .cancelled: sem.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        l.start(queue: queue)
        _ = sem.wait(timeout: .now() + 3)
        if ready, let p = l.port?.rawValue {
            listener = l
            return p
        }
        l.cancel()
        return nil
    }

    // MARK: - Connections

    private func handle(_ c: NWConnection) {
        c.start(queue: queue)
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else { c.cancel(); return }
            var buf = buffer
            if let data = data { buf.append(data) }
            if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(c, head: String(decoding: buf[..<r.lowerBound], as: UTF8.self))
            } else if error != nil || isComplete || buf.count > 64 * 1024 {
                c.cancel()
            } else {
                self.receive(c, buffer: buf)
            }
        }
    }

    private func respond(_ c: NWConnection, head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count >= 2 else { return fail(c, 400, "Bad Request") }
        let method = String(parts[0])
        guard method == "GET" || method == "HEAD" else { return fail(c, 405, "Method Not Allowed") }

        var raw = String(parts[1])
        if let q = raw.firstIndex(where: { $0 == "?" || $0 == "#" }) { raw = String(raw[..<q]) }
        let path = raw.removingPercentEncoding ?? raw
        if path.contains("..") { return fail(c, 403, "Forbidden") }

        var rel = String(path.drop(while: { $0 == "/" }))
        if rel.isEmpty { rel = "index.html" }
        var url = root.appendingPathComponent(rel).standardizedFileURL
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            url = url.appendingPathComponent("index.html")
        }
        guard url.path.hasPrefix(root.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value,
              let fh = try? FileHandle(forReadingFrom: url) else {
            return fail(c, 404, "Not Found")
        }

        // Optional single byte range.
        var start: UInt64 = 0
        var end: UInt64 = size == 0 ? 0 : size - 1
        var status = "200 OK"
        var extra = ""
        if let rl = lines.dropFirst().first(where: { $0.lowercased().hasPrefix("range:") }),
           let eq = rl.range(of: "bytes=") {
            let spec = rl[eq.upperBound...].split(separator: ",").first.map(String.init) ?? ""
            let ab = spec.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if ab.count == 2 {
                if ab[0].isEmpty, let n = UInt64(ab[1]), n > 0 {          // suffix: last n bytes
                    start = size > n ? size - n : 0
                } else if let a = UInt64(ab[0]) {
                    start = a
                    if let b = UInt64(ab[1]) { end = min(b, end) }
                }
            }
            if start > end || start >= size {
                return fail(c, 416, "Range Not Satisfiable")
            }
            status = "206 Partial Content"
            extra = "Content-Range: bytes \(start)-\(end)/\(size)\r\n"
        }
        let length = end - start + 1

        let mime: String
        switch url.pathExtension.lowercased() {
        case "html", "htm": mime = "text/html; charset=utf-8"
        case "js", "mjs": mime = "text/javascript; charset=utf-8"
        case "css": mime = "text/css; charset=utf-8"
        case "json", "map": mime = "application/json"
        case "wasm": mime = "application/wasm"
        case "png": mime = "image/png"
        case "jpg", "jpeg": mime = "image/jpeg"
        case "svg": mime = "image/svg+xml"
        case "ico": mime = "image/x-icon"
        case "woff2": mime = "font/woff2"
        case "woff": mime = "font/woff"
        case "ttf": mime = "font/ttf"
        case "txt", "md": mime = "text/plain; charset=utf-8"
        case "webmanifest": mime = "application/manifest+json"
        default: mime = "application/octet-stream"
        }

        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(mime)\r\n"
        header += "Content-Length: \(length)\r\n"
        header += "Accept-Ranges: bytes\r\n"
        header += "Cache-Control: no-cache\r\n"
        header += "Access-Control-Allow-Origin: *\r\n"
        header += extra
        header += "Connection: close\r\n\r\n"

        if method == "HEAD" {
            c.send(content: Data(header.utf8), completion: .contentProcessed { _ in c.cancel() })
            return
        }

        fh.seek(toFileOffset: start)
        let body = fh.readData(ofLength: Int(length))
        fh.closeFile()
        var payload = Data(header.utf8)
        payload.append(body)
        c.send(content: payload, completion: .contentProcessed { _ in c.cancel() })
    }

    private func fail(_ c: NWConnection, _ code: Int, _ msg: String) {
        let body = "\(code) \(msg)\n"
        let header = "HTTP/1.1 \(code) \(msg)\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data((header + body).utf8), completion: .contentProcessed { _ in c.cancel() })
    }

    deinit { listener?.cancel() }
}
