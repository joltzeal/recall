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

package enum UpdateStage: Sendable {
    case verifying, restarting
}

package enum UpdateError: Error {
    case location, invalidPackage, restart, recovery, pendingWork
}

package protocol UpdateServing: Sendable {
    var currentVersion: String { get }
    var repository: String { get }
    func check() async throws -> AppUpdate?
    func install(_ update: AppUpdate,
                 progress: @MainActor @Sendable (UpdateStage) throws -> Void,
                 relaunch: @MainActor @Sendable (URL) async throws -> Void) async throws
}
