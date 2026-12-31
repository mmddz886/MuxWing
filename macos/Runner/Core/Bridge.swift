import Foundation
import Network

// A private HTTP adapter for the Codex instance managed by this launcher.
// Its bearer token is random and scoped to the instance, never the upstream key.
final class ChatBridge: @unchecked Sendable {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
    private let responses: Bool
    private let allowed: [String]?
    private let baseURL: URL
    private let apiKey: String
    private let token: String
    private let queue = DispatchQueue(label: "local.muxwing.chat-bridge")
    private let session: URLSession
    private var listener: NWListener?
    private var peers: [ObjectIdentifier: Peer] = [:]
    // Mutable peer state is confined to the serial listener queue.
    private final class Peer: @unchecked Sendable {
        let socket: NWConnection
        var bytes = Data()
        var offset = 0, length = 0
        var route = ""
        var task: URLSessionDataTask?
        var relay: ResponseRelay?
        var closed = false
        init(_ socket: NWConnection) { self.socket = socket }
        func close() {
            closed = true
            relay?.stop()
            relay = nil
            task?.cancel()
            socket.cancel()
        }
    }
    // URLSession delegates and NWConnection callbacks use the same serial
    // queue. Forward each chunk as it arrives; never buffer an entire turn.
    private final class ResponseRelay: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        weak var owner: ChatBridge?
        weak var peer: Peer?
        var transport: URLSession?
        private var started = false, finished = false
        private var outstanding = 0
        init(owner: ChatBridge, peer: Peer) {
            self.owner = owner
            self.peer = peer
        }
        func start(_ request: URLRequest) {
            guard let owner, let peer else { return }
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 300
            config.timeoutIntervalForResource = 3600
            let callbacks = OperationQueue()
            callbacks.maxConcurrentOperationCount = 1
            callbacks.underlyingQueue = owner.queue
            let session = URLSession(configuration: config, delegate: self, delegateQueue: callbacks)
            transport = session
            let task = session.dataTask(with: request)
            peer.task = task
            task.resume()
        }
        func stop() {
            finished = true
            transport?.invalidateAndCancel()
            transport = nil
        }
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) { completionHandler(nil) }
        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            guard let owner, let peer, !peer.closed, !finished, let http = response as? HTTPURLResponse else {
                completionHandler(.cancel)
                return
            }
            let code = http.statusCode
            guard (200...299).contains(code) else {
                finished = true
                owner.fail(
                    peer, (400...599).contains(code) ? code : 502,
                    (300...399).contains(code) ? "已拒绝重定向。请填写最终地址。" : "上游返回 HTTP \(code)，请检查端点、密钥、模型与额度。")
                completionHandler(.cancel)
                return
            }
            let mime = http.mimeType?.lowercased() == "text/event-stream" ? "text/event-stream" : "application/json"
            let header =
                "HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nConnection: close\r\nTransfer-Encoding: chunked\r\nCache-Control: no-store\r\n\r\n"
            started = true
            send(Data(header.utf8))
            completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !finished, started, !data.isEmpty else { return }
            var chunk = Data((String(data.count, radix: 16) + "\r\n").utf8)
            chunk.append(data)
            chunk.append(contentsOf: [13, 10])
            send(chunk)
        }
        private func send(_ bytes: Data, last: Bool = false) {
            guard let peer, !peer.closed else { return }
            let count = bytes.count
            outstanding += count
            if outstanding > 8 * 1024 * 1024 {
                owner?.finish(peer)
                return
            }
            peer.socket.send(
                content: bytes,
                completion: .contentProcessed { [weak self, weak peer] error in
                    guard let self, let peer, !peer.closed else { return }
                    self.outstanding -= count
                    if last || error != nil { self.owner?.finish(peer) }
                })
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard !finished, let peer, !peer.closed, let owner else { return }
            finished = true
            if !started {
                owner.fail(peer, 502, "无法连接 Responses 接口，请检查地址或网络。")
            } else if error != nil {
                owner.finish(peer)
            } else {
                send(Data("0\r\n\r\n".utf8), last: true)
            }
        }
    }
    init(baseURL: URL, apiKey: String, token: String, responses: Bool = false, allowed: [String]? = nil) {
        self.allowed = allowed
        self.responses = responses
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.token = token
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = 210
        c.timeoutIntervalForResource = 240
        session = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }
    func start() throws -> URL {
        guard !token.isEmpty, !apiKey.isEmpty, !apiKey.contains(where: { $0.isWhitespace || $0.isNewline }),
            let host = baseURL.host?.lowercased(), baseURL.user == nil, baseURL.password == nil,
            baseURL.query == nil, baseURL.fragment == nil,
            baseURL.scheme?.lowercased() == "https"
                || (baseURL.scheme == "http" && ["127.0.0.1", "localhost", "[::1]"].contains(host))
        else { throw URLError(.badURL) }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let server = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        server.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        server.newConnectionHandler = { [weak self] conn in
            guard let self, self.listener != nil, self.peers.count < 32 else {
                conn.cancel()
                return
            }
            let peer = Peer(conn)
            self.peers[ObjectIdentifier(peer)] = peer
            conn.stateUpdateHandler = { [weak self, weak peer] state in
                if case .failed = state, let peer { self?.finish(peer) }
            }
            conn.start(queue: self.queue)
            self.queue.asyncAfter(deadline: .now() + 15) { [weak self, weak peer] in
                if let peer, peer.task == nil { self?.finish(peer) }
            }
            self.receive(peer)
        }
        listener = server
        server.start(queue: queue)
        guard ready.wait(timeout: .now() + 3) == .success, let port = server.port,
            let url = URL(string: "http://127.0.0.1:\(port.rawValue)/v1")
        else {
            stop()
            throw URLError(.cannotConnectToHost)
        }
        return url
    }
    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            for peer in peers.values { peer.close() }
            peers.removeAll()
            session.invalidateAndCancel()
        }
    }
    deinit {
        listener?.cancel()
        for peer in peers.values { peer.close() }
        session.invalidateAndCancel()
    }
    private func finish(_ peer: Peer) {
        if !peer.closed {
            peers.removeValue(forKey: ObjectIdentifier(peer))
            peer.close()
        }
    }
    private func receive(_ peer: Peer) {
        peer.socket.receive(minimumIncompleteLength: 1, maximumLength: 131072) {
            [weak self, weak peer] bytes, _, eof, error in
            guard let self, let peer, !peer.closed else { return }
            guard error == nil, let bytes, !bytes.isEmpty else {
                self.finish(peer)
                return
            }
            peer.bytes.append(bytes)
            if peer.offset == 0 {
                if let mark = peer.bytes.range(of: Data("\r\n\r\n".utf8)) {
                    peer.offset = mark.upperBound
                    guard peer.offset <= 32768, let head = String(data: peer.bytes[..<mark.lowerBound], encoding: .utf8)
                    else {
                        self.fail(peer, 400, "本地请求头无效。")
                        return
                    }
                    guard self.parse(head, peer) else { return }
                } else if peer.bytes.count > 32768 {
                    self.finish(peer)
                    return
                }
            }
            if peer.offset > 0 && peer.bytes.count >= peer.offset + peer.length {
                guard peer.bytes.count == peer.offset + peer.length else {
                    self.finish(peer)
                    return
                }
                self.forward(peer)
            } else if eof {
                self.finish(peer)
            } else {
                self.receive(peer)
            }
        }
    }
    private func parse(_ head: String, _ peer: Peer) -> Bool {
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3 else {
            finish(peer)
            return false
        }
        var h: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let i = line.firstIndex(of: ":") else {
                finish(peer)
                return false
            }
            let key = line[..<i].lowercased()
            guard h[key] == nil else {
                finish(peer)
                return false
            }
            h[key] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        guard h["authorization"] == "Bearer " + token else {
            fail(peer, 401, "本地认证失败。")
            return false
        }
        guard h["upgrade"] == nil else {
            fail(peer, 426, "请使用 HTTP Responses 接口。")
            return false
        }
        guard h["transfer-encoding"] == nil, (h["content-encoding"] ?? "identity") == "identity",
            let count = Int(h["content-length"] ?? "0"), (0...64 * 1024 * 1024).contains(count)
        else {
            fail(peer, 400, "本地请求过大或编码不受支持。")
            return false
        }
        peer.length = count
        let path = first[1].prefix { $0 != "?" }
        if first[0] == "POST" && path == "/v1/responses" {
            peer.route = responses ? "responses" : "chat/completions"
        } else if responses && first[0] == "POST" && path == "/v1/responses/compact" {
            peer.route = "responses/compact"
        } else if first[0] == "GET" && path == "/v1/models" {
            peer.route = "models"
        } else {
            fail(peer, 404, "此接口不支持当前转接方式。")
            return false
        }
        return true
    }
    private func forward(_ peer: Peer) {
        var request = URLRequest(url: baseURL.appendingPathComponent(peer.route))
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let codec = ChatCodec()
        let models = peer.route == "models"
        if models, let allowed {
            let rows = allowed.map { ["id": $0, "object": "model"] }
            guard let data = try? JSONSerialization.data(withJSONObject: ["object": "list", "data": rows] as [String: Any])
            else { return fail(peer, 500, "无法读取已选模型。") }
            return send(peer, 200, "application/json", data)
        }
        if !models {
            do {
                let body = peer.bytes[peer.offset...]
                if let allowed {
                    guard let object = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                          let id = object["model"] as? String, allowed.contains(id)
                    else { return fail(peer, 400, "请先勾选此模型。") }
                }
                request.httpBody = try responses ? body : codec.encodeRequest(body)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            } catch {
                fail(peer, 400, "无法转换这条会话。请使用支持 Responses 的配置。")
                return
            }
        }
        peer.bytes = Data()
        if responses {
            request.setValue(
                peer.route == "responses" ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
            let relay = ResponseRelay(owner: self, peer: peer)
            peer.relay = relay
            relay.start(request)
            return
        }
        let task = session.dataTask(with: request) { [weak self, weak peer] body, response, error in
            self?.queue.async { [weak self, weak peer] in
                guard let self, let peer, !peer.closed else { return }
                guard error == nil, let status = (response as? HTTPURLResponse)?.statusCode else {
                    self.fail(peer, 502, "无法连接 Chat Completions 端点，请检查地址或网络。")
                    return
                }
                guard (200...299).contains(status), let body else {
                    if codec.requestedFast, [400, 403, 422].contains(status), let body,
                       ChatCodec.rejectsFast(body) {
                        self.fail(peer, status, "服务商不接受当前快速模式。请在 MuxWing 编辑此 API 配置，关闭「快速模式」并保存，重开对应窗口后手动重试。")
                        return
                    }
                    let detail = (300...399).contains(status) ? "已拒绝重定向，请填写最终地址。" : "请检查模型、密钥、配额和端点。"
                    self.fail(peer, (400...599).contains(status) ? status : 502, "上游返回 HTTP \(status)。" + detail)
                    return
                }
                do {
                    let content = try models ? codec.models(body) : codec.events(body)
                    self.send(peer, 200, models ? "application/json" : "text/event-stream", content)
                } catch { self.fail(peer, 502, "上游未返回可用的 Chat Completions 数据，请确认模型支持工具调用。") }
            }
        }
        peer.task = task
        task.resume()
    }
    private func fail(_ peer: Peer, _ status: Int, _ message: String) {
        let json = ["error": ["message": message, "type": "bridge_error", "code": "http_\(status)"]]
        send(peer, status, "application/json", (try? JSONSerialization.data(withJSONObject: json)) ?? Data())
    }
    private func send(_ peer: Peer, _ status: Int, _ type: String, _ body: Data) {
        let reason = status == 200 ? "OK" : "Error"
        var data = Data(
            "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
                .utf8)
        data.append(body)
        peer.socket.send(
            content: data,
            completion: .contentProcessed { [weak self, weak peer] _ in
                if let peer { self?.finish(peer) }
            })
    }
}

// One translator per request. No conversation state or credentials are cached here.
private final class ChatCodec: @unchecked Sendable {
    typealias Object = [String: Any]
    private let invalid = URLError(.cannotParseResponse)
    private var model = ""
    private var names: [String: (name: String, namespace: String?, custom: Bool)] = [:]
    private var aliases: [String: String] = [:]
    private func json(_ obj: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: obj, options: .withoutEscapingSlashes)
    }
    private func string(_ obj: Any) throws -> String { String(decoding: try json(obj), as: UTF8.self) }
    private func tools(_ list: [Object], namespace: String? = nil) -> [Object] {
        var out = [Object]()
        for t in list {
            guard let name = t["name"] as? String, let kind = t["type"] as? String else { continue }
            if kind == "namespace", let children = t["tools"] as? [Object] {
                out += tools(children, namespace: name)
                continue
            }
            guard ["function", "custom"].contains(kind) else { continue }
            let alias = (namespace.map { $0 + "__" } ?? "") + name
            let exported =
                alias.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil && names[alias] == nil
                ? alias : "bridge_func_\(names.count)"
            names[exported] = (name, namespace, kind == "custom")
            aliases[alias] = exported
            var definition: Object = ["name": exported, "description": t["description"] as? String ?? ""]
            if kind == "custom" {
                definition["parameters"] =
                    [
                        "type": "object", "properties": ["input": ["type": "string"]], "required": ["input"],
                        "additionalProperties": false,
                    ] as Object
            } else {
                definition["parameters"] = t["parameters"] ?? ["type": "object", "properties": Object()] as Object
            }
            out.append(["type": "function", "function": definition])
        }
        return out
    }
    private func text(_ raw: Any?, images: Bool) -> Any {
        if let s = raw as? String { return s }
        var parts = [Object]()
        var hasImage = false
        for p in raw as? [Object] ?? [] {
            if let s = p["text"] as? String {
                parts.append(["type": "text", "text": s])
            } else if let url = p["image_url"] as? String {
                if images {
                    hasImage = true
                    parts.append(["type": "image_url", "image_url": ["url": url]])
                } else {
                    parts.append(["type": "text", "text": "[Image omitted in tool result]"])
                }
            }
        }
        if hasImage { return parts }
        return parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
    private(set) var requestedFast = false
    static func rejectsFast(_ data: Data) -> Bool {
        guard data.count <= 16384,
              let json = try? JSONSerialization.jsonObject(with: data) as? Object else { return false }
        let error = json["error"] as? Object ?? json
        if error["param"] as? String == "service_tier", let code = error["code"] as? String,
           ["unsupported_parameter", "unsupported_value", "invalid_value", "invalid_parameter", "unknown_parameter"].contains(code) {
            return true
        }
        guard let message = (error["message"] as? String)?.lowercased(),
              message.contains("service_tier") || message.contains("service tier") else { return false }
        return ["unsupported", "not supported", "does not support", "not available", "not allowed",
                "unknown parameter", "unrecognized", "invalid value", "不支持", "不允许", "不可用"]
            .contains { message.contains($0) }
    }
    func encodeRequest(_ data: Data) throws -> Data {
        guard let r = try JSONSerialization.jsonObject(with: data) as? Object,
            let model = r["model"] as? String, !model.isEmpty, r["previous_response_id"] as? String == nil
        else { throw invalid }
        self.model = model
        var params: Object = ["model": model, "stream": false]
        requestedFast = r["service_tier"] as? String == "priority"
        if requestedFast { params["service_tier"] = "priority" }
        let defs = tools(r["tools"] as? [Object] ?? [])
        if !defs.isEmpty {
            params["tools"] = defs
            if let choice = r["tool_choice"] as? String { params["tool_choice"] = choice }
        }
        var messages = [Object]()
        var calls = [Object]()
        var results = [String: String]()
        func flush() {
            guard !calls.isEmpty else { return }
            messages.append(["role": "assistant", "content": NSNull(), "tool_calls": calls])
            for c in calls {
                guard let id = c["id"] as? String else { continue }
                messages.append([
                    "role": "tool", "tool_call_id": id,
                    "content": results[id] ?? "[Missing tool result. Do not assume the operation succeeded.]",
                ])
            }
            calls.removeAll()
            results.removeAll()
        }
        if let s = r["instructions"] as? String, !s.isEmpty { messages.append(["role": "system", "content": s]) }
        if let s = r["input"] as? String { messages.append(["role": "user", "content": s]) }
        for x in r["input"] as? [Object] ?? [] {
            let kind = x["type"] as? String ?? "message"
            switch kind {
            case "message":
                flush()
                guard let role = x["role"] as? String, ["user", "assistant", "developer", "system"].contains(role)
                else { throw invalid }
                messages.append([
                    "role": role == "developer" ? "system" : role,
                    "content": text(x["content"], images: role == "user"),
                ])
            case "function_call", "custom_tool_call":
                guard let id = x["call_id"] as? String, let name = x["name"] as? String else { throw invalid }
                if !results.isEmpty { flush() }
                let alias = ((x["namespace"] as? String).map { $0 + "__" } ?? "") + name
                let args =
                    kind == "custom_tool_call"
                    ? try string(["input": x["input"] as? String ?? ""]) : x["arguments"] as? String ?? "{}"
                calls.append([
                    "id": id, "type": "function", "function": ["name": aliases[alias] ?? alias, "arguments": args],
                ])
            case "custom_tool_call_output", "function_call_output":
                guard let id = x["call_id"] as? String else { throw invalid }
                let value = text(x["output"], images: false) as? String ?? ""
                if calls.contains(where: { $0["id"] as? String == id }) {
                    results[id] = value
                } else {
                    messages.append(["role": "assistant", "content": "[Earlier tool result] " + value])
                }
            case "compaction", "item_reference": throw invalid
            default: break
            }
        }
        flush()
        guard !messages.isEmpty else { throw invalid }
        params["messages"] = messages
        if let temp = r["temperature"] { params["temperature"] = temp }
        if let n = r["max_output_tokens"] as? Int { params["max_tokens"] = n }
        if var format = (r["text"] as? Object)?["format"] as? Object, format["type"] as? String == "json_schema" {
            format.removeValue(forKey: "type")
            params["response_format"] = ["type": "json_schema", "json_schema": format] as Object
        }
        return try json(params)
    }
    func models(_ data: Data) throws -> Data {
        guard let r = try JSONSerialization.jsonObject(with: data) as? Object, let rows = r["data"] as? [Object] else {
            throw invalid
        }
        let models = rows.compactMap { $0["id"] as? String }.map { ["id": $0, "object": "model"] }
        return try json(["object": "list", "data": models] as Object)
    }
    func events(_ data: Data) throws -> Data {
        guard let r = try JSONSerialization.jsonObject(with: data) as? Object,
            let choice = (r["choices"] as? [Object])?.first, let message = choice["message"] as? Object,
            choice["finish_reason"] as? String != "length"
        else { throw invalid }
        let rid = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var resp: Object = [
            "id": "resp_" + rid, "object": "response", "created_at": Int(Date().timeIntervalSince1970), "model": model,
            "status": "in_progress", "output": [Object](),
        ]
        var seq = 0
        var bytes = Data()
        var output = [Object]()
        func event(_ type: String, _ d: Object) throws {
            var value = d
            value["sequence_number"] = seq
            value["type"] = type
            seq += 1
            bytes.append(Data("event: \(type)\ndata: ".utf8))
            bytes.append(try json(value))
            bytes.append(Data("\n\n".utf8))
        }
        try event("response.created", ["response": resp])
        let content = text(message["content"], images: false) as? String ?? ""
        let reply = content.isEmpty ? message["refusal"] as? String ?? "" : content
        if !reply.isEmpty {
            let mid = "msg_" + rid
            var item: Object = [
                "id": mid, "type": "message", "role": "assistant", "status": "in_progress", "content": [Object](),
            ]
            try event("response.output_item.added", ["output_index": 0, "item": item])
            try event(
                "response.output_text.delta", ["output_index": 0, "item_id": mid, "content_index": 0, "delta": reply])
            item["content"] = [["type": "output_text", "text": reply, "annotations": [String]()] as Object]
            item["status"] = "completed"
            try event("response.output_item.done", ["output_index": 0, "item": item])
            output.append(item)
        }
        for call in message["tool_calls"] as? [Object] ?? [] {
            guard let f = call["function"] as? Object, let alias = f["name"] as? String,
                let tool = names[alias], let args = f["arguments"] as? String
            else { throw invalid }
            let index = output.count
            let mid = "fc_\(rid)_\(index)"
            var item: Object = [
                "type": tool.custom ? "custom_tool_call" : "function_call", "name": tool.name, "id": mid,
                "call_id": call["id"] as? String ?? "call_" + mid, "status": "in_progress",
            ]
            if let ns = tool.namespace { item["namespace"] = ns }
            let key = tool.custom ? "input" : "arguments"
            item[key] = ""
            try event("response.output_item.added", ["output_index": index, "item": item])
            if tool.custom {
                guard let s = (try JSONSerialization.jsonObject(with: Data(args.utf8)) as? Object)?["input"] as? String
                else { throw invalid }
                item[key] = s
            } else {
                try event(
                    "response.function_call_arguments.delta", ["output_index": index, "item_id": mid, "delta": args])
                item[key] = args
            }
            item["status"] = "completed"
            try event("response.output_item.done", ["output_index": index, "item": item])
            output.append(item)
        }
        guard !output.isEmpty else { throw invalid }
        resp["output"] = output
        resp["status"] = "completed"
        if let u = r["usage"] as? Object {
            let input = u["prompt_tokens"] as? Int ?? 0
            let out = u["completion_tokens"] as? Int ?? 0
            resp["usage"] = [
                "input_tokens": input, "output_tokens": out,
                "total_tokens": u["total_tokens"] as? Int ?? (input &+ out),
            ]
        }
        try event("response.completed", ["response": resp])
        return bytes
    }
}
