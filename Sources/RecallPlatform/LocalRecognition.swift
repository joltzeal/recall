import Foundation
import Vision
import RecallContracts

public actor LocalRecognition: ImageRecognition {
    public init() {}

    public func captureRegion() async throws -> Data? {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "selection.png")
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-i", "-x", "-t", "png", file.path]
        capture.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try capture.run()
        try await withTaskCancellationHandler {
            while capture.isRunning {
                try await Task.sleep(for: .milliseconds(100))
            }
        } onCancel: {
            if capture.isRunning { capture.terminate() }
        }
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try Data(contentsOf: file)
    }

    public func recognize(_ image: Data) async throws -> String {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = AppLanguage.current.recognitionLanguages
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(data: image).perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
