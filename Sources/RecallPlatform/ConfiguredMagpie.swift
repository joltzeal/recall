import Foundation
import RecallContracts

public struct ConfiguredMagpie: ConversationModelRouting, SemanticFolderJudging, FilingVision {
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

    public func generate(_ text: String) async throws -> String {
        try await Magpie(model: chat.currentValue).generate(text)
    }

    public func generate(_ text: String, onChunk: @escaping @Sendable (String) async -> Void) async throws -> String {
        try await Magpie(model: chat.currentValue).generate(text, onChunk: onChunk)
    }

    public func evaluate(_ input: DecisionInput) async throws -> WebVerdict {
        try await Magpie(model: decision.currentValue).evaluate(input)
    }

    package func decideFolders(_ input: FolderDecisionInput) async throws -> [FolderDecision] {
        try await Magpie(model: decision.currentValue).decideFolders(input)
    }

    package func membership(topic: String, examples: [String], summaries: [String]) async throws -> [Double] {
        try await Magpie(model: decision.currentValue).membership(topic: topic, examples: examples, summaries: summaries)
    }

    package func describe(preview: Data, request: WritingRequest) async throws -> String {
        try await Magpie(model: chat.currentValue).describe(preview: preview, request: request)
    }

    package func conversationModel(id: String?) throws -> any ConversationModel {
        try Magpie(model: id ?? chat.currentValue)
    }
}
