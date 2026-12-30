import Foundation
import Network

// MARK: - 局域网网卡地址

enum LANAddress {
    static func ipv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp, !isLoopback, let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var sockaddr = addr.pointee
                let host = UnsafeMutablePointer<CChar>.allocate(capacity: Int(INET_ADDRSTRLEN))
                defer { host.deallocate() }
                if inet_ntop(AF_INET, &sockaddr, host, socklen_t(INET_ADDRSTRLEN)) != nil,
                   let ip = String(cString: host, encoding: .utf8) {
                    if !ip.hasPrefix("169.254.") {
                        result.append(ip)
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        // 优先私网网段，并去重
        let preferred = result.filter { ip in
            ip.hasPrefix("192.168.") || ip.hasPrefix("10.") ||
            (ip.hasPrefix("172.") && (16...31).contains(Int(ip.split(separator: ".").dropFirst().first ?? "0") ?? 0))
        }
        let ordered = preferred + result.filter { !preferred.contains($0) }
        return Array(Set(ordered))
    }
}

// MARK: - HTTP 模型

struct HTTPRequest: Sendable {
    let method: String
    let rawPath: String
    /// 按 "/" 分段逐个百分号解码后的路径段（可安全包含 assetId 中的 "/"）
    let pathSegments: [String]
    let query: [String: String]
    let headers: [String: String]
    let body: Data

    var path: String {
        "/" + pathSegments.joined(separator: "/")
    }

    func queryValue(_ key: String, default defaultValue: String? = nil) -> String? {
        query[key] ?? defaultValue
    }

    func decodeJSON<T: Decodable>(_ type: T.Type) throws -> T {
        guard !body.isEmpty else { throw APIError.badRequest("请求体为空，需要 JSON") }
        do {
            return try JSONDecoder().decode(type, from: body)
        } catch {
            throw APIError.badRequest("JSON 解析失败：\(error.localizedDescription)")
        }
    }
}

struct HTTPResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data

    static func json(_ object: Encodable, status: Int = 200) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = (try? encoder.encode(AnyEncodable(object))) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: data)
    }

    static func rawJSON(_ data: Data, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: data)
    }

    static func html(_ string: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(string.utf8))
    }

    static func text(_ string: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data(string.utf8))
    }

    static func data(_ data: Data, mimeType: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": mimeType], body: data)
    }

    static func empty(status: Int = 204) -> HTTPResponse {
        HTTPResponse(status: status, headers: [:], body: Data())
    }

    static func apiError(_ error: APIError) -> HTTPResponse {
        json(ErrorResponse(error: error.description, code: error.code), status: error.statusCode)
    }

    func serialized() -> Data {
        let reason = HTTPURLResponse.localizedString(forStatusCode: status)
        var headerLines = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Length: \(body.count)",
            "Connection: close",
            "Access-Control-Allow-Origin: *",
            "Access-Control-Allow-Methods: GET, POST, DELETE, OPTIONS",
            "Access-Control-Allow-Headers: Content-Type, Authorization, X-API-Token",
            "Access-Control-Max-Age: 86400",
            "X-Content-Type-Options: nosniff",
            "Cache-Control: no-store"
        ]
        for (key, value) in headers where !key.isEmpty {
            headerLines.append("\(key): \(value)")
        }
        var out = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        out.append(body)
        return out
    }
}

private struct AnyEncodable: Encodable {
    let wrapped: Encodable
    init(_ wrapped: Encodable) { self.wrapped = wrapped }
    func encode(to encoder: Encoder) throws { try wrapped.encode(to: encoder) }
}

// MARK: - 服务状态

enum ServerStatus: Sendable, Equatable {
    case idle
    case starting
    case running
    case failed(String)
}

// MARK: - 局域网 HTTP 服务

/// 基于 Network.framework 的 NWListener，绑定 0.0.0.0:<port>，允许同局域网设备访问，
/// 并通过 Bonjour 广播 _photobridge._tcp。前台运行时可用；iOS 切后台后系统可能挂起监听。
final class LANHTTPServer: @unchecked Sendable {
    let port: UInt16
    let bonjourName: String
    private let bonjourType = "_photobridge._tcp"
    private let requestHandler: @Sendable (HTTPRequest) async -> HTTPResponse
    private let statusHandler: @Sendable (ServerStatus, [String]) -> Void

    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: Set<HTTPConnection> = []
    private var currentStatus: ServerStatus = .idle
    private var currentURLs: [String] = []

    var status: ServerStatus {
        lock.lock(); defer { lock.unlock() }
        return currentStatus
    }

    var lanURLs: [String] {
        lock.lock(); defer { lock.unlock() }
        return currentURLs
    }

    init(
        port: UInt16 = 8088,
        bonjourName: String = "PhotoBridge",
        requestHandler: @escaping @Sendable (HTTPRequest) async -> HTTPResponse,
        statusHandler: @escaping @Sendable (ServerStatus, [String]) -> Void = { _, _ in }
    ) {
        self.port = port
        self.bonjourName = bonjourName
        self.requestHandler = requestHandler
        self.statusHandler = statusHandler
    }

    func start() {
        lock.lock()
        if listener != nil { lock.unlock(); return }
        currentStatus = .starting
        lock.unlock()
        statusHandler(.starting, [])

        do {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                throw APIError.badRequest("无效端口号：\(port)")
            }
            let newListener = try NWListener(using: .tcp, on: nwPort)
            newListener.service = NWListener.Service(name: bonjourName, type: bonjourType)

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    let urls = LANAddress.ipv4Addresses().map { "http://\($0):\(self.port)" }
                    self.lock.lock()
                    self.currentStatus = .running
                    self.currentURLs = urls
                    self.lock.unlock()
                    self.statusHandler(.running, urls)
                case .failed(let error):
                    let message = error.localizedDescription
                    self.lock.lock()
                    self.currentStatus = .failed(message)
                    self.currentURLs = []
                    self.lock.unlock()
                    self.statusHandler(.failed(message), [])
                case .waiting(let error):
                    let message = "等待网络：\(error.localizedDescription)"
                    self.lock.lock()
                    self.currentStatus = .failed(message)
                    self.lock.unlock()
                    self.statusHandler(.failed(message), [])
                case .cancelled, .setup:
                    break
                @unknown default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                guard let self = self else { connection.cancel(); return }
                let handler = HTTPConnection(connection: connection) { [weak self] request in
                    guard let self = self else { return HTTPResponse.empty(status: 503) }
                    return await self.requestHandler(request)
                }
                self.lock.lock()
                self.connections.insert(handler)
                self.lock.unlock()
                handler.onFinish = { [weak self] in
                    guard let self = self else { return }
                    self.lock.lock()
                    self.connections.remove(handler)
                    self.lock.unlock()
                }
                handler.start()
            }

            lock.lock()
            listener = newListener
            lock.unlock()
            newListener.start(queue: DispatchQueue(label: "com.qinglu.photobridge.listener", qos: .userInitiated))
        } catch {
            let message = error.localizedDescription
            lock.lock()
            currentStatus = .failed(message)
            listener = nil
            lock.unlock()
            statusHandler(.failed(message), [])
        }
    }

    func stop() {
        lock.lock()
        let active = listener
        let sockets = connections
        listener = nil
        connections.removeAll()
        currentStatus = .idle
        currentURLs = []
        lock.unlock()
        active?.cancel()
        for socket in sockets { socket.cancel() }
        statusHandler(.idle, [])
    }

    deinit { stop() }
}

// MARK: - 单连接 HTTP/1.1 解析

private final class HTTPConnection: Hashable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.qinglu.photobridge.conn", qos: .userInitiated)
    private let respond: @Sendable (HTTPRequest) async -> HTTPResponse
    var onFinish: (() -> Void)?

    private var buffer = Data()
    private var headerEnd: Int?
    private var contentLength = 0
    private var expectContinue = false
    private var isClosed = false

    init(connection: NWConnection, respond: @escaping @Sendable (HTTPRequest) async -> HTTPResponse) {
        self.connection = connection
        self.respond = respond
    }

    static func == (lhs: HTTPConnection, rhs: HTTPConnection) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish() }
            if case .cancelled = state { self?.finish() }
        }
        connection.start(queue: queue)
        receive()
    }

    func cancel() { finish() }

    private func finish() {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
        onFinish?()
    }

    private func receive() {
        guard !isClosed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self, !self.isClosed else { return }
            if let data = data, !data.isEmpty {
                self.buffer.append(data)
                self.processBuffer()
            }
            if isComplete || error != nil {
                self.finish()
            } else if !self.isClosed {
                self.receive()
            }
        }
    }

    private func processBuffer() {
        if headerEnd == nil {
            guard let range = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > 131072 { sendErrorAndClose(400, "HTTP 头过大") }
                return
            }
            headerEnd = range.lowerBound + 4
            let headerData = buffer.subdata(in: 0..<range.lowerBound)
            let headerText = String(data: headerData, encoding: .utf8) ?? ""
            let lines = headerText.components(separatedBy: "\r\n")
            guard let requestLine = lines.first else { sendErrorAndClose(400, "无效请求"); return }

            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
            contentLength = Int(headers["content-length"] ?? "0") ?? 0
            expectContinue = (headers["expect"] ?? "").lowercased().contains("100-continue")
            if contentLength > 8 * 1024 * 1024 { sendErrorAndClose(413, "请求体超过 8MB"); return }
            if expectContinue {
                connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
            }
            parseAndDispatch(requestLine: requestLine, headers: headers)
            return
        }

        guard let end = headerEnd else { return }
        if buffer.count - end >= contentLength {
            parseAndDispatch(requestLine: nil, headers: [:])
        }
    }

    private var parsedRequestLine: String?
    private var parsedHeaders: [String: String] = [:]

    private func parseAndDispatch(requestLine: String?, headers: [String: String]) {
        if let requestLine = requestLine {
            parsedRequestLine = requestLine
            parsedHeaders = headers
        }
        guard let line = parsedRequestLine, let end = headerEnd else { return }
        let bodyStart = end
        let bodyEnd = min(buffer.count, bodyStart + contentLength)
        guard bodyEnd - bodyStart >= contentLength else { return }
        let body = buffer.subdata(in: bodyStart..<bodyEnd)
        buffer.removeAll(keepingCapacity: false)

        let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2 else { sendErrorAndClose(400, "无效请求行"); return }
        let method = parts[0].uppercased()
        let rawPath = parts[1]
        let pathAndQuery = rawPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPathOnly = String(pathAndQuery.first ?? "/")
        let rawQuery = pathAndQuery.count > 1 ? String(pathAndQuery[1]) : ""
        let segments = rawPathOnly.split(separator: "/", omittingEmptySubsequences: false)
            .dropFirst()
            .map { ($0 as NSString).removingPercentEncoding ?? String($0) }
        var query: [String: String] = [:]
        for pair in rawQuery.split(separator: "&", omittingEmptySubsequences: true) {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = decodeQuery(String(kv.first ?? ""))
            let value = kv.count > 1 ? decodeQuery(String(kv[1])) : ""
            if !key.isEmpty { query[key] = value }
        }
        let request = HTTPRequest(
            method: method,
            rawPath: rawPathOnly,
            pathSegments: segments,
            query: query,
            headers: parsedHeaders,
            body: body
        )

        Task { [weak self] in
            guard let self = self, !self.isClosed else { return }
            let response = await self.respond(request)
            self.send(response)
        }
    }

    private func decodeQuery(_ value: String) -> String {
        (value.replacingOccurrences(of: "+", with: " ") as NSString).removingPercentEncoding ?? value
    }

    private func send(_ response: HTTPResponse) {
        guard !isClosed else { return }
        connection.send(content: response.serialized(), completion: .contentProcessed { [weak self] error in
            guard let self = self else { return }
            if error != nil { self.finish() }
            else { self.finish() }
        })
    }

    private func sendErrorAndClose(_ status: Int, _ message: String) {
        let resp = HTTPResponse.text(message, status: status)
        send(resp)
    }
}
