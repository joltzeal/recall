import Foundation
import Testing
import RecallContracts
@testable import RecallPlatform

@Test func customGatewayStaysOnLoopback() throws {
    let request = try Magpie.request(.models, environment: [
        "RECALL_MAGPIE_PORT": "12345", "RECALL_MAGPIE_TOKEN": "example-value"
    ])
    #expect(request.url?.absoluteString == "http://127.0.0.1:12345/v1/models")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer example-value")
    for value in ["0", "65536", "80@example.org"] {
        #expect(throws: WorkspaceError.self) {
            try Magpie.request(.models, environment: ["RECALL_MAGPIE_PORT": value])
        }
    }
    #expect(throws: WorkspaceError.self) {
        try Magpie.request(.models, environment: ["RECALL_MAGPIE_TOKEN": "value\nHeader"])
    }
}

private final class StubGateway: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              url.scheme == "http", url.host == "127.0.0.1", url.port == 3425,
              request.value(forHTTPHeaderField: "Authorization") == "Bearer magpie-recall",
              let reply = responseBody(url),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func responseBody(_ url: URL) -> String? {
        switch (request.httpMethod, url.path) {
        case ("GET", "/v1/models"):
            if request.value(forHTTPHeaderField: "X-Magpie-Deciders") == "1" {
                return """
                {"data":[{"id":"local"},{"id":"group/match","kind":"decision","native_endpoints":["/v1/systemone"]},
                {"id":"other","kind":"decision","native_endpoints":["/v1/decisions"]}]}
                """
            }
            return """
            {"data":[{"id":"local"},{"id":"local"},{"id":"group/chat","kind":"chat"},
            {"id":"group/match","kind":"decision"},{"id":"draw","kind":"image"}]}
            """
        case ("POST", "/v1/systemone"):
            return #"{"answers":{"importance":{"type":"score","score":1.5}}}"#
        case ("POST", "/v1/chat/completions"):
            return request.value(forHTTPHeaderField: "Accept") == "text/event-stream" ? """
            data: {"choices":[{"delta":{"content":"回答"}}]}

            data: {"choices":[{"delta":{"content":"内容"}}]}

            data: {"choices":[{"delta":{"content":"。"},"finish_reason":"stop"}]}

            data: [DONE]

            """ : #"{"choices":[{"message":{"content":"draft"}}]}"#
        default: return nil
        }
    }

    override func stopLoading() {}
}

@Test func magpieSeparatesChatAndDecisionModelsAndRoutesMatchingLocally() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubGateway.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let chat = try await Magpie.models(for: .chat, session: session)
    let decisions = try await Magpie.models(for: .decision, session: session)
    #expect(chat == ["local", "group/chat"])
    #expect(decisions == ["group/match"])
    let provider = try Magpie(model: try #require(decisions.first), session: session)
    let result = try await provider.evaluate(DecisionInput(resource: [:], projects: [], repository: false))
    #expect(result.importance == 1.5)
}

@Test func localProviderThroughStub() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubGateway.self]
    let provider = try Magpie(model: "local", session: URLSession(configuration: config))
    let value = try await provider.generate("test")
    #expect(value == "draft")
}

private actor StreamLog {
    private(set) var frames = [String]()
    func append(_ text: String) { frames.append(text) }
}

@Test func streamingDeliversEachTextFrameAndReturnsTheCompleteAnswer() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubGateway.self]
    let provider = try Magpie(model: "local", session: URLSession(configuration: config))
    let log = StreamLog()
    let answer = try await provider.generate("提问") { await log.append($0) }
    #expect(answer == "回答内容。")
    #expect(await log.frames == ["回答", "内容", "。"])
}
