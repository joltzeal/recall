import Foundation

public enum CredentialKind: String, CaseIterable, Codable, Sendable {
    case api = "API 密钥", login = "登录账号", token = "Token", environment = "环境变量"
    case oauth = "OAuth", database = "数据库", server = "服务器", cloud = "云服务", custom = "自定义"

    public var fields: [CredentialField] {
        switch self {
        case .api: [.init("API Key"), .init("Base URL", .url), .init("控制台", .url)]
        case .login: [.init("用户名", .text), .init("密码"), .init("网站", .url), .init("邮箱", .text)]
        case .token: [.init("Token"), .init("权限范围", .text), .init("控制台", .url)]
        case .environment: [.init("变量")]
        case .oauth: [.init("Client ID", .text), .init("Client Secret"), .init("回调地址", .url), .init("Token URL", .url)]
        case .database: [.init("Host", .text), .init("Port", .number), .init("Database", .text),
                         .init("用户名", .text), .init("密码"), .init("连接串")]
        case .server: [.init("地址", .text), .init("Port", .number), .init("用户名", .text), .init("密码")]
        case .cloud: [.init("Access Key ID", .text), .init("Secret Access Key"),
                      .init("Region", .text), .init("Endpoint", .url)]
        case .custom: [.init("密钥")]
        }
    }
}

public struct CredentialField: Identifiable, Codable, Sendable, Equatable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case secret = "敏感", text = "文本", url = "网址", multiline = "多行敏感", number = "数字", date = "日期"
    }
    public let id: UUID
    public var name: String
    public var kind: Kind
    public var value: String
    public var variable: String
    public var hidden: Bool { kind == .secret || kind == .multiline }
    // Template names are also stored in existing backups. Only translate built-in labels.
    private static let templateNames = Set(CredentialKind.allCases.flatMap { $0.fields.map(\.name) })
    package var displayName: String { Self.templateNames.contains(name) ? L10n.text(name) : name }
    package var isUsername: Bool { name == "用户名" && !hidden }

    public init(_ name: String, _ kind: Kind = .secret, value: String = "", variable: String = "") {
        id = UUID()
        self.name = name
        self.kind = kind
        self.value = value
        self.variable = variable
    }

    public var website: URL? {
        guard kind == .url, let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }
}

public struct Credential: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var name = ""
    public var kind: CredentialKind
    public var fields: [CredentialField]
    public var projects: Set<UUID>
    public var environment = ""
    public var tags = ""
    public var note = ""
    public var favorite = false
    public var expires: Date?
    public var created = Date()
    public var modified = Date()
    public var lastUsed: Date?

    public init(kind: CredentialKind, projects: Set<UUID> = []) {
        id = UUID()
        self.kind = kind
        fields = kind.fields
        self.projects = projects
    }

    public var primary: CredentialField? {
        fields.first { $0.hidden && !$0.value.isEmpty } ?? fields.first { !$0.value.isEmpty }
    }

    public func due(within days: Int, now: Date = Date()) -> Bool {
        guard let expires, let limit = Calendar.current.date(byAdding: .day, value: days, to: now) else { return false }
        return LocalDay.key(expires) <= LocalDay.key(limit)
    }

    public func matches(_ query: String, projectNames: [UUID: String]) -> Bool {
        let terms = [name, tags, environment, L10n.searchTerms(kind.rawValue)] + projects.compactMap { projectNames[$0] }
            + fields.flatMap { [$0.name, $0.displayName, $0.variable] }
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            terms.contains { $0.localizedStandardContains(String(word)) }
        }
    }

    public func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              primary != nil || (kind == .environment && !fields.isEmpty) else {
            throw WorkspaceError.invalid(L10n.text("请填写名称和至少一个字段值。"))
        }
        var variables = Set<String>()
        guard Set(fields.map(\.id)).count == fields.count else { throw WorkspaceError.invalid(L10n.text("字段重复。")) }
        for field in fields {
            guard !field.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw WorkspaceError.invalid(L10n.text("请填写字段名称。"))
            }
            if kind == .environment || !field.variable.isEmpty {
                guard VaultEnvironment.valid(field.variable), variables.insert(field.variable).inserted else {
                    throw WorkspaceError.invalid(L10n.text("请检查环境变量名是否为空、重复或包含特殊字符。"))
                }
            }
            if field.kind == .number && !field.value.isEmpty && Double(field.value)?.isFinite != true {
                throw WorkspaceError.invalid(L10n.text("请检查数字字段。"))
            }
            if field.kind == .date && !field.value.isEmpty && LocalDay.date(field.value) == nil {
                throw WorkspaceError.invalid(L10n.text("日期格式为 YYYY-MM-DD。"))
            }
        }
    }
}

public enum VaultPIN {
    public static func valid(_ value: String) -> Bool {
        value.wholeMatch(of: /[0-9]{4,8}/) != nil
    }
}

/// This capability is never registered as a RecordReader or collaboration tool.
public protocol CredentialVault: Sendable {
    var supportsTouchID: Bool { get }
    func touchIDEnabled() async throws -> Bool
    func capture(_ item: Credential) async throws
    func unlockWithTouchID() async throws -> VaultSnapshot
    func exists() async throws -> Bool
    func create(pin: String, backup: Data?) async throws -> VaultSnapshot
    func unlock(pin: String) async throws -> VaultSnapshot
    func readBackup(_ data: Data, pin: String) async throws -> [Credential]
}

public protocol VaultWriter: Sendable {
    func configure(pin: String?, touchID: Bool, revision: Int64) async throws -> VaultSnapshot
    func save(_ items: [Credential], revision: Int64) async throws -> VaultSnapshot
    func backup(revision: Int64) async throws -> Data
}

public struct VaultSnapshot: Sendable {
    public let items: [Credential]
    public let revision: Int64
    public let writer: any VaultWriter

    public let pendingCount: Int

    public init(items: [Credential], revision: Int64, writer: any VaultWriter, pendingCount: Int = 0) {
        self.pendingCount = pendingCount
        self.items = items
        self.revision = revision
        self.writer = writer
    }
}
