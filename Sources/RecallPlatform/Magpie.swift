import Foundation
import RecallContracts

public struct Magpie: ToolCalling, DecisionServing, FilingVision {
    let model: String
    let session: URLSession

    private static let gateway: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    public init(model: String) throws {
        try self.init(model: model, session: Self.gateway)
    }

    init(model: String, session: URLSession) throws {
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkspaceError.invalid(L10n.text("请选择模型。"))
        }
        self.model = model
        self.session = session
    }

    enum Endpoint: String {
        case chat = "chat/completions"
        case decision = "systemone"
        case models
    }

    static func request(_ endpoint: Endpoint, body: Data? = nil, stream: Bool = false,
                        environment: [String: String] = ProcessInfo.processInfo.environment) throws -> URLRequest {
        try Task.checkCancellation()
        // The gateway is local even when a developer chooses a different port.
        let port = environment["RECALL_MAGPIE_PORT"] ?? "3425"
        let token = environment["RECALL_MAGPIE_TOKEN"] ?? "magpie-recall"
        guard let number = UInt16(port), number > 0,
              !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }),
              let url = URL(string: "http://127.0.0.1:\(number)/v1/" + endpoint.rawValue) else {
            throw WorkspaceError.unavailable
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    enum ModelKind: String { case chat, decision }

    private struct Catalog: Decodable {
        struct Entry: Decodable {
            let id: String
            let kind: String?
            let native_endpoints: [String]?
        }
        let data: [Entry]
    }

    static func models(for kind: ModelKind, session: URLSession = gateway) async throws -> [String] {
        var request = try request(.models)
        if kind == .decision {
            // Magpie adds System One entries alongside the regular chat catalog.
            request.setValue("1", forHTTPHeaderField: "X-Magpie-Deciders")
        }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw WorkspaceError.unavailable }
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        var seen = Set<String>()
        return catalog.data.compactMap { entry in
            guard (entry.kind ?? "chat") == kind.rawValue,
                  kind != .decision || entry.native_endpoints?.contains("/v1/systemone") != false,
                  !entry.id.isEmpty, seen.insert(entry.id).inserted else { return nil }
            return entry.id
        }
    }

    private func chatRequest(_ text: String, stream: Bool) throws -> URLRequest {
        guard !text.isEmpty, text.utf8.count <= 131072 else {
            throw WorkspaceError.invalid(L10n.text("请检查文本长度。"))
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "model": model, "messages": [["role": "user", "content": text]], "stream": stream
        ])
        return try Self.request(.chat, body: body, stream: stream)
    }

    private struct Response: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                struct Call: Decodable {
                    struct Function: Decodable {
                        let name: String?
                        let arguments: String?
                    }
                    let index: Int?
                    let id: String?
                    let type: String?
                    let function: Function?
                }
                let content: String?
                let reasoning_content: String?
                let tool_calls: [Call]?
            }
            let message: Message?
            let delta: Message?
            let finish_reason: String?
        }
        let choices: [Choice]
    }

    package func describe(preview: Data, request: WritingRequest) async throws -> String {
        guard let image = CollectionThumbnail.decode(preview), let data = CollectionThumbnail.encode(image)?.data,
              data.count <= 5_000_000 else { throw WorkspaceError.unavailable }
        let content: [[String: Any]] = [
            ["type": "text", "text": request.text],
            ["type": "image_url", "image_url": ["url": "data:image/png;base64," + data.base64EncodedString()]]
        ]
        let payload: [String: Any] = ["model": model, "messages": [["role": "user", "content": content]], "stream": false]
        return try await completion(Self.request(.chat, body: JSONSerialization.data(withJSONObject: payload)))
    }

    public func generate(_ text: String) async throws -> String {
        try await completion(chatRequest(text, stream: false))
    }

    private func completion(_ request: URLRequest) async throws -> String {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let result = try JSONDecoder().decode(Response.self, from: data).choices.first?.message?.content,
              !result.isEmpty else { throw WorkspaceError.unavailable }
        return result
    }

    public func generate(_ text: String, onChunk: @escaping @Sendable (String) async -> Void) async throws -> String {
        let request = try chatRequest(text, stream: true)
        return try await stream(request, tools: false, onChunk: onChunk).text
    }

    package func chat(_ request: WritingRequest, onChunk: @escaping @Sendable (String) async -> Void) async throws -> String {
        try await respond(request, functions: [], history: [], onChunk: onChunk).text
    }

    package func respond(_ request: WritingRequest, functions: [ModelFunction], history: [ToolExchange],
                         onChunk: @escaping @Sendable (String) async -> Void) async throws -> ModelTurn {
        let conversation = request.messages.isEmpty ? [ChatMessage(.user, request.text)] : request.messages
        var messages: [[String: Any]] = conversation.map { ["role": $0.role.rawValue, "content": $0.content] }
        let exchangeStart = messages.count
        for exchange in history {
            let turn = exchange.turn
            guard turn.calls.count == exchange.outputs.count else { throw WorkspaceError.unavailable }
            var assistant: [String: Any] = ["role": "assistant", "content": turn.text]
            if !turn.calls.isEmpty {
                assistant["tool_calls"] = turn.calls.map { call -> [String: Any] in
                    ["type": "function", "id": call.id,
                     "function": ["name": call.name, "arguments": call.arguments]]
                }
            }
            assistant["reasoning_content"] = turn.reasoning
            messages.append(assistant)
            for (call, output) in zip(turn.calls, exchange.outputs) {
                messages.append(["role": "tool", "tool_call_id": call.id, "content": output])
            }
            if let guidance = exchange.guidance {
                messages.append(["role": "user", "content": guidance])
            }
        }
        let tools = functions.map { item -> [String: Any] in
            let fields = item.fields.mapValues { ["type": "string", "description": $0] }
            let schema: [String: Any] = ["type": "object", "properties": fields,
                                         "required": item.required, "additionalProperties": false]
            return ["type": "function", "function": ["name": item.name, "description": item.description,
                                                       "parameters": schema] as [String: Any]]
        }
        var payload: [String: Any] = ["model": model, "messages": messages, "stream": true]
        if !tools.isEmpty {
            payload["tools"] = tools
            payload["tool_choice"] = "auto"
        }
        var body = try JSONSerialization.data(withJSONObject: payload)
        if body.count > 524288, history.count > 1 {
            // Trim old observations first. Preserve the final exchange and never split a tool call/result pair.
            let latest = messages.count - 1 - (history.last?.outputs.count ?? 0) - (history.last?.guidance == nil ? 0 : 1)
            for index in exchangeStart..<latest where messages[index]["role"] as? String == "tool" {
                if let output = messages[index]["content"] as? String {
                    messages[index]["content"] = ContextManager.fit(output, bytes: 1024)
                }
            }
            payload["messages"] = messages
            body = try JSONSerialization.data(withJSONObject: payload)
            for exchange in history.dropLast() where body.count > 524288 {
                let count = 1 + exchange.outputs.count + (exchange.guidance == nil ? 0 : 1)
                messages.removeSubrange(exchangeStart..<(exchangeStart + count))
                payload["messages"] = messages
                body = try JSONSerialization.data(withJSONObject: payload)
            }
        }
        guard body.count <= 524288 else { throw WorkspaceError.invalid(L10n.text("工具上下文过长，请分次交办。")) }
        do {
            return try await stream(Self.request(.chat, body: body, stream: true), tools: !tools.isEmpty, onChunk: onChunk)
        } catch GatewayError.rejectedTools {
            guard history.isEmpty else { throw WorkspaceError.invalid(L10n.text("模型无法继续处理工具结果。")) }
            let answer = try await chat(request, onChunk: onChunk)
            return ModelTurn(text: L10n.text("当前模型未接受工具请求，以下为文字回复。") + "\n\n" + answer, calls: [])
        }
    }

    private enum GatewayError: Error { case rejectedTools }

    private func stream(_ request: URLRequest, tools: Bool,
                        onChunk: @escaping @Sendable (String) async -> Void) async throws -> ModelTurn {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw WorkspaceError.unavailable }
        if tools && [400, 422, 501].contains(http.statusCode) { throw GatewayError.rejectedTools }
        guard (200..<300).contains(http.statusCode) else { throw WorkspaceError.unavailable }
        var answer = ""
        var reasoning = ""
        var calls = [Int: ModelCall]()
        var complete = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            let event = line.hasPrefix("data:")
            guard event || line.hasPrefix("{") else { continue }
            let payload = line.dropFirst(event ? 5 : 0).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { complete = calls.isEmpty; break }
            let result = try JSONDecoder().decode(Response.self, from: Data(payload.utf8))
            guard let choice = result.choices.first else { continue }
            let message = choice.delta ?? choice.message
            if tools, let thought = message?.reasoning_content {
                guard reasoning.utf8.count + thought.utf8.count <= 65536 else { throw WorkspaceError.unavailable }
                reasoning += thought
            }
            for (position, part) in (message?.tool_calls ?? []).enumerated() {
                let index = part.index ?? position
                guard tools, (0..<6).contains(index), part.type == nil || part.type == "function",
                      choice.message != nil || part.index != nil else { throw WorkspaceError.unavailable }
                var call = calls[index] ?? ModelCall(id: "", name: "", arguments: "")
                call.id += part.id ?? ""
                call.name += part.function?.name ?? ""
                call.arguments += part.function?.arguments ?? ""
                guard call.id.utf8.count <= 256, call.name.utf8.count <= 64,
                      call.arguments.utf8.count <= 65536 else { throw WorkspaceError.invalid(L10n.text("工具参数过长。")) }
                calls[index] = call
            }
            if let chunk = message?.content, !chunk.isEmpty {
                guard answer.utf8.count + chunk.utf8.count <= 65536 else {
                    throw WorkspaceError.invalid(L10n.text("AI 回复过长，请缩小范围重试。"))
                }
                answer += chunk
                if calls.isEmpty { await onChunk(chunk) }
            }
            if let reason = choice.finish_reason {
                complete = reason == (calls.isEmpty ? "stop" : "tool_calls")
                break
            }
            if choice.message != nil { complete = true; break }
        }
        try Task.checkCancellation()
        let ordered = (0..<calls.count).compactMap { calls[$0] }
        guard complete, !answer.isEmpty || !ordered.isEmpty, calls.count == ordered.count,
              ordered.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty }),
              Set(ordered.map(\.id)).count == ordered.count else { throw WorkspaceError.unavailable }
        return ModelTurn(text: answer, calls: ordered, reasoning: reasoning.isEmpty ? nil : reasoning)
    }
}

private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
