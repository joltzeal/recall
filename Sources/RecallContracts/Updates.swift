import Foundation

package struct AppUpdate: Sendable, Equatable {
    package let version: String
    package let filename: String
    package let digest: String
    package let size: Int

    package init(version: String, filename: String, digest: String, size: Int) {
        self.version = version
        self.filename = filename
        self.digest = digest
        self.size = size
    }
}

package protocol UpdateServing: Sendable {
    var currentVersion: String { get }
    func check() async throws -> AppUpdate?
    func download(_ update: AppUpdate, to destination: URL) async throws
}
