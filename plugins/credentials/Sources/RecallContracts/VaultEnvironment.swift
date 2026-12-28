import Foundation

public enum VaultEnvironment {
    public static func valid(_ key: String) -> Bool {
        key.wholeMatch(of: /[a-zA-Z_][a-zA-Z_0-9]*/) != nil
    }

    /// Parse data only. No shell expansion, interpolation or command substitution.
    public static func parse(_ source: String) throws -> [CredentialField] {
        guard source.utf8.count <= 1024 * 1024 else { throw WorkspaceError.invalid(L10n.text("ENV 内容超过 1 MB。")) }
        var lines = source.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).makeIterator()
        var result = [CredentialField]()
        var names = Set<String>()
        while let raw = lines.next() {
            var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line.removeFirst(7) }
            guard let separator = line.firstIndex(of: "=") else { throw WorkspaceError.invalid(L10n.text("每行需要填写 变量名=值。")) }
            let name = line[..<separator].trimmingCharacters(in: .whitespaces)
            guard valid(name), names.insert(name).inserted else {
                throw WorkspaceError.invalid(L10n.text("请检查变量名和重复行。"))
            }
            var tail = line[line.index(after: separator)...].drop(while: \.isWhitespace)
            var value = ""
            if let quote = tail.first, quote == "\"" || quote == "'" {
                tail.removeFirst()
                var escaped = false
                while true {
                    guard let ch = tail.popFirst() else {
                        guard let next = lines.next() else { throw WorkspaceError.invalid(L10n.text("请检查 ENV 引号。")) }
                        if escaped { value.append("\\"); escaped = false }
                        value.append("\n")
                        tail = next
                        continue
                    }
                    if escaped {
                        switch ch {
                        case "n" where quote == "\"": value.append("\n")
                        case "r" where quote == "\"": value.append("\r")
                        case "t" where quote == "\"": value.append("\t")
                        case quote, "\\": value.append(ch)
                        default: value.append("\\"); value.append(ch)
                        }
                        escaped = false
                    } else if ch == "\\" { escaped = true }
                    else if ch == quote { break }
                    else { value.append(ch) }
                }
                let rest = tail.drop(while: \.isWhitespace)
                guard rest.isEmpty || rest.first == "#" else { throw WorkspaceError.invalid("引号后存在多余内容。") }
            } else {
                value = tail.prefix(while: { $0 != "#" }).trimmingCharacters(in: .whitespaces)
            }
            result.append(CredentialField(name, value: value, variable: name))
        }
        guard !result.isEmpty else { throw WorkspaceError.invalid(L10n.text("请先输入环境变量。")) }
        return result
    }

    public static func line(_ field: CredentialField) -> String {
        let value = field.value
        if value.wholeMatch(of: /[A-Za-z0-9_:.\/+=@%-]*/) != nil { return field.variable + "=" + value }
        let quoted = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return field.variable + "=\"" + quoted + "\""
    }

    public static func block(_ fields: [CredentialField]) throws -> String {
        let keys = fields.map(\.variable)
        guard !keys.isEmpty, keys.allSatisfy(valid), Set(keys).count == keys.count else {
            throw WorkspaceError.invalid(L10n.text("请检查选中的变量名是否缺失或重复。"))
        }
        return fields.map(line).joined(separator: "\n")
    }
}
