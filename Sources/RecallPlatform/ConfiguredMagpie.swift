import Foundation
import RecallContracts

public struct ConfiguredMagpie: ToolCalling, FolderDecisionServing {
    public init() {}

    private let chat = ModelSetting(key: "recall.ai.model", label: L10n.text("文本生成"),
                                    defaultValue: "auto/deepseek-v4.1-flash") {
        try await Magpie.models(for: .chat)
    }
    private let decision = ModelSetting(key: "recall.ai.decisionModel", label: L10n.text("决策模型"),
                                        defaultValue: "typesafe/jev-latest") {
        try await Magpie.models(for: .decision)
    }
    public var modelSetting: ModelSetting? { chat }
    public var decisionModelSetting: ModelSetting? { decision }

    private func provider(for setting: ModelSetting) throws -> Magpie {
        let chosen = UserDefaults.standard.string(forKey: setting.key)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return try Magpie(model: chosen.isEmpty ? setting.defaultValue : chosen)
    }

    public func generate(_ text: String) async throws -> String {
        try await provider(for: chat).generate(text)
    }

    public func generate(_ text: String, onChunk: @escaping @Sendable (String) async -> Void) async throws -> String {
        try await provider(for: chat).generate(text, onChunk: onChunk)
    }

    public func evaluate(_ input: DecisionInput) async throws -> WebVerdict {
        try await provider(for: decision).evaluate(input)
    }

    package func decideFolders(_ input: FolderDecisionInput) async throws -> [FolderDecision] {
        try await provider(for: decision).decideFolders(input)
    }

    package func respond(_ request: WritingRequest, functions: [ModelFunction], history: [ToolExchange],
                         onChunk: @escaping @Sendable (String) async -> Void) async throws -> ModelTurn {
        try await provider(for: chat).respond(request, functions: functions, history: history, onChunk: onChunk)
    }
}
