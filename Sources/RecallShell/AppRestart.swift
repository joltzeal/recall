import AppKit
import RecallContracts

@MainActor
enum AppRestart {
    private static let previousPID = "RECALL_UPDATE_PREVIOUS_PID"

    static var waitingForPreviousInstance: Bool {
        guard let value = ProcessInfo.processInfo.environment[previousPID], let pid = pid_t(value),
              pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              kill(pid, 0) == 0,
              let previous = NSRunningApplication(processIdentifier: pid), !previous.isTerminated,
              previous.bundleIdentifier == Bundle.main.bundleIdentifier else { return false }
        return true
    }

    static func launch(_ url: URL) async throws -> NSRunningApplication {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.environment = [previousPID: String(ProcessInfo.processInfo.processIdentifier)]
        let app: NSRunningApplication
        do {
            app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        } catch {
            throw UpdateError.restart
        }
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path else {
            throw UpdateError.restart
        }
        let deadline = ContinuousClock.now + .seconds(15)
        while !app.isFinishedLaunching && !app.isTerminated && ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch {
                app.terminate()
                throw error
            }
        }
        guard app.isFinishedLaunching, !app.isTerminated else {
            app.terminate()
            throw UpdateError.restart
        }
        return app
    }
}
