import Foundation

typealias Object = [String: Any]

struct Failure: Error, Equatable {
    let code: String
    let message: String

    init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }

    static let invalid = Failure("invalid_params", "请检查输入后重试。")
    static let denied = Failure("permission_denied", "请检查插件授权和当前账户。")
    static let frame = Failure("invalid_frame", "协议消息无效或超出大小限制。")
    static let cancelled = Failure("cancelled", "已取消。")
    static let malformed = Failure("provider_unavailable", "服务返回的数据格式异常。")
    static let expired = Failure("unauthorized", "请重新登录 Nexus Vault。")
    static let unavailable = Failure("provider_unavailable", "服务暂时不可用。")
    static let missing = Failure("not_found", "缓存已更新，请刷新列表。")
    static let changed = Failure("conflict", "所选内容已更新，请重新打开并确认。")

    var payload: Object {
        ["code": code, "message": message, "retryable": false]
    }
}

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String {
        self[key] as? String ?? ""
    }

    func identifier(_ key: String) throws -> String {
        guard let value = UUID(uuidString: string(key)) else { throw Failure.invalid }
        return value.uuidString.lowercased()
    }
}

// One action per process. Only the active request may receive a host callback.
final class Wire {
    static let limit = 1 << 20
    private var buffer = Data()
    private var sequence = 0
    private var invocation = ""

    private func read() throws -> Object? {
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = buffer[..<end]
                guard line.count <= Self.limit,
                      let frame = try? JSONSerialization.jsonObject(with: line) as? Object else {
                    throw Failure.frame
                }
                buffer.removeSubrange(...end)
                return frame
            }
            guard buffer.count <= Self.limit else { throw Failure.frame }
            let part = FileHandle.standardInput.availableData
            if part.isEmpty {
                guard buffer.isEmpty else { throw Failure.frame }
                return nil
            }
            buffer.append(part)
        }
    }

    private func send(_ object: Object) throws {
        var data = try JSONSerialization.data(withJSONObject: object)
        guard data.count <= Self.limit else { throw Failure.frame }
        data.append(10)
        try FileHandle.standardOutput.write(contentsOf: data)
    }

    func request(_ method: String, _ params: Object) throws -> Object {
        sequence += 1
        let id = "p-\(sequence)"
        var arguments = params
        arguments["invocation"] = invocation
        try send(["id": id, "method": method, "params": arguments])
        guard let reply = try read() else { throw Failure.cancelled }
        if reply.string("method") == "cancel",
           (reply["params"] as? Object)?.string("id") == invocation {
            throw Failure.cancelled
        }
        guard reply.string("id") == id, reply["method"] == nil,
              (reply["error"] == nil) != (reply["result"] == nil) else { throw Failure.frame }
        if let error = reply["error"] as? Object {
            switch error.string("code") {
            case "cancelled": throw Failure.cancelled
            case "permission_denied": throw Failure.denied
            case "conflict": throw Failure.changed
            default: throw Failure.unavailable
            }
        }
        guard let result = reply["result"] as? Object else { throw Failure.frame }
        return result
    }

    func run() {
        var plugin: Plugin?
        var handshake = ""
        do {
            while let frame = try read() {
                invocation = ""
                let method = frame.string("method")
                if method == "shutdown" || method == "cancel" { return }
                let id = frame.string("id")
                guard id.hasPrefix("h-"), id.count <= 128, id != handshake,
                      let params = frame["params"] as? Object else { throw Failure.frame }
                invocation = id
                if method == "initialize", plugin == nil {
                    handshake = id
                    let instance = try Plugin(wire: self, params: params)
                    plugin = instance
                    try send(["id": id, "result": instance.capabilities])
                } else if let plugin, method == "invoke" || method == "search" {
                    let result = try plugin.handle(method, params)
                    try send(["id": id, "result": result])
                    return
                } else {
                    throw Failure("unknown_method", "请先完成握手并调用已授权的动作。")
                }
            }
        } catch {
            let failure = error as? Failure ?? Failure.unavailable
            var frame: Object = ["error": failure.payload]
            if !invocation.isEmpty { frame["id"] = invocation }
            try? send(frame)
        }
    }
}
