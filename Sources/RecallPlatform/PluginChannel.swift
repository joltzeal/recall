import Foundation
import Darwin
import RecallContracts

typealias PluginObject = [String: Any]

/// One child per request. Only the host ends of the pipes are nonblocking.
final class PluginChannel {
    private let task = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let folder: URL
    private var buffer = Data()
    private let limit = 1 << 20
    private var deadline = ContinuousClock.now + .seconds(3)

    init(binary: Data) throws {
        folder = try PluginArchive.scratch()
        do {
            let entry = try PluginArchive.write(binary, in: folder)
            // Sandbox literals require the kernel path, including the /private prefix on macOS.
            guard let canonical = realpath(entry.path, nil) else { throw WorkspaceError.unavailable }
            defer { free(canonical) }
            let path = String(cString: canonical)
            let profile = """
            (version 1)
            (deny default (with no-log))
            (import "system.sb")
            (deny network*)
            (allow process-exec (literal (param "ENTRY")))
            (allow file-read* file-map-executable (literal (param "ENTRY")))
            """
            task.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            task.arguments = ["-D", "ENTRY=" + path, "-p", profile, path]
            task.currentDirectoryURL = folder
            task.environment = ["LANG": "en_US.UTF-8"]
            task.standardError = FileHandle.nullDevice
            task.standardInput = input
            task.standardOutput = output
            let writer = input.fileHandleForWriting.fileDescriptor
            guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0, fcntl(writer, F_SETFL, O_NONBLOCK) == 0,
                  fcntl(output.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else {
                throw WorkspaceError.unavailable
            }
            try task.run()
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw WorkspaceError.invalid(L10n.text("无法启动隔离进程，请检查本机对沙盒的支持。"))
        }
    }

    func close() {
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        if task.isRunning { kill(task.processIdentifier, SIGKILL) }
        // Process reaps the child asynchronously. Its launch run loop may belong to another executor.
        try? FileManager.default.removeItem(at: folder)
    }

    func beginAction() { deadline = .now + .seconds(15) }

    func check() throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw WorkspaceError.invalid(L10n.text("插件响应超时。")) }
    }

    func send(_ message: PluginObject, isolation: isolated (any Actor)? = #isolation) async throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        guard data.count <= limit else { throw WorkspaceError.invalid(L10n.text("插件消息超过 1 MiB。")) }
        data.append(10)
        while !data.isEmpty {
            try check()
            let count = data.withUnsafeBytes { bytes in
                Darwin.write(input.fileHandleForWriting.fileDescriptor, bytes.baseAddress, bytes.count)
            }
            if count > 0 { data.removeFirst(count) }
            else if errno == EAGAIN || errno == EINTR { try await Task.sleep(for: .milliseconds(4)) }
            else { throw WorkspaceError.unavailable }
        }
    }

    func receive(isolation: isolated (any Actor)? = #isolation) async throws -> PluginObject {
        var chunk = [UInt8](repeating: 0, count: 16384)
        while true {
            try check()
            if let end = buffer.firstIndex(of: 10) {
                let line = buffer[..<end]
                guard line.count <= limit, let message = try JSONSerialization.jsonObject(with: line) as? PluginObject
                else { throw WorkspaceError.invalid(L10n.text("插件消息格式有误。")) }
                buffer.removeSubrange(...end)
                return message
            }
            guard buffer.count <= limit else { throw WorkspaceError.invalid(L10n.text("插件消息超过 1 MiB。")) }
            let count = Darwin.read(output.fileHandleForReading.fileDescriptor, &chunk, chunk.count)
            if count > 0 { buffer.append(contentsOf: chunk.prefix(count)) }
            else if count < 0 && (errno == EAGAIN || errno == EINTR) {
                try await Task.sleep(for: .milliseconds(4))
            } else { throw WorkspaceError.invalid(L10n.text("插件进程已退出，请检查沙盒与协议版本。")) }
        }
    }
}
