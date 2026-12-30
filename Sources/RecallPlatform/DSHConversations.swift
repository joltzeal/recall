import Foundation
import RecallContracts

extension LocalConversations {
    struct DSHEntry {
        let modified: Date
        let fileNumber: UInt64
        let bytes: Int
        let conversation: AgentConversation?
    }

    func dsh(_ since: Date) throws -> [AgentConversation] {
        let manager = FileManager.default
        let root = home.appending(path: ".dsh/sessions")
        guard manager.fileExists(atPath: root.path) else { return [] }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey,
                                      .contentModificationDateKey, .fileSizeKey, .fileIdentifierKey]
        func children(_ url: URL) throws -> [URL] {
            try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                            options: [.skipsHiddenFiles]).filter {
                let info = try $0.resourceValues(forKeys: Set(keys))
                return info.isDirectory == true && info.isSymbolicLink != true
            }
        }
        var fresh = [URL: DSHEntry]()
        var unreadable = false
        for group in try children(root) {
            for folder in try children(group) {
                try Task.checkCancellation()
                let name = folder.lastPathComponent
                guard let key = UUID(uuidString: name.hasPrefix("session-") ? String(name.dropFirst(8)) : name) else { continue }
                let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
                guard let file = files.first(where: {
                    $0.lastPathComponent.hasPrefix("session.") && ["jsonl", "zstd", "zst"].contains($0.pathExtension)
                }), let info = try? file.resourceValues(forKeys: Set(keys)),
                info.isRegularFile == true, info.isSymbolicLink == false,
                let modified = info.contentModificationDate, modified >= since, let bytes = info.fileSize else { continue }
                let number = UInt64(truncatingIfNeeded: info.fileIdentifier ?? 0)
                let previous = dshCache[file].flatMap { $0.fileNumber == number ? $0 : nil }
                if let hit = previous, hit.modified == modified, hit.bytes == bytes {
                    fresh[file] = hit
                    continue
                }
                do {
                    let appended = number != 0 && bytes > (previous?.bytes ?? 0)
                    let item = try Self.readDSH(file, key: key, modified: modified, previous: appended ? previous : nil)
                    fresh[file] = DSHEntry(modified: modified, fileNumber: number, bytes: bytes, conversation: item)
                } catch {
                    try Task.checkCancellation()
                    unreadable = true
                    fresh[file] = previous
                }
            }
        }
        dshCache = fresh
        if unreadable && fresh.values.allSatisfy({ $0.conversation == nil }) { throw WorkspaceError.unavailable }
        return fresh.values.compactMap(\.conversation)
    }

    private struct Event: Decodable {
        struct Payload: Decodable {
            struct Reason: Decodable { let kind: String? }
            let title: String?
            let reason: Reason?
        }
        let type: String
        let id: String?
        let cwd: String?
        let delegationDepth: Int?
        let time: Double?
        let data: Payload?
    }

    // DSH v4 appends independent zstd frames. Stream through a fixed local decoder,
    // with no shell, arguments from the session, network access or temporary transcript.
    static func readDSH(_ file: URL, key: UUID, modified: Date, previous: DSHEntry? = nil) throws -> AgentConversation? {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let decoder = Process()
        let reader: FileHandle
        var baseline: AgentConversation?
        if file.pathExtension == "jsonl" {
            reader = input
        } else {
            // Reuse the last complete state only at an independent frame boundary.
            if let previous, let cached = previous.conversation {
                let offset = UInt64(previous.bytes)
                try input.seek(toOffset: offset)
                if try input.read(upToCount: 4) == Data([0x28, 0xb5, 0x2f, 0xfd]) { baseline = cached }
                try input.seek(toOffset: baseline == nil ? 0 : offset)
            }
            let candidates = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]
            guard let binary = candidates.first(where: FileManager.default.isExecutableFile(atPath:))
            else { throw WorkspaceError.unavailable }
            let pipe = Pipe()
            reader = pipe.fileHandleForReading
            decoder.executableURL = URL(fileURLWithPath: binary)
            decoder.arguments = ["-d", "-q", "-c", "-M64MB"]
            decoder.environment = [:]
            decoder.currentDirectoryURL = URL(fileURLWithPath: "/")
            decoder.standardInput = input
            decoder.standardOutput = pipe
            decoder.standardError = FileHandle.nullDevice
            try decoder.run()
        }
        defer {
            if reader !== input {
                try? reader.close()
                if decoder.isRunning { decoder.terminate() }
                decoder.waitUntilExit()
            }
        }

        var directory = baseline?.directory
        var title = baseline?.title
        var started = baseline?.started
        var phase = baseline?.phase
        var token = baseline?.turn ?? ""
        var validated = baseline != nil
        var partial = Data()
        var total = 0
        let json = JSONDecoder()
        while let block = try reader.read(upToCount: 65536), !block.isEmpty {
            try Task.checkCancellation()
            total += block.count
            guard total <= 256 * 1024 * 1024 else { throw WorkspaceError.unavailable }
            partial.append(block)
            while let index = partial.firstIndex(of: 10) {
                let line = partial[..<index]
                partial.removeFirst(line.count + 1)
                guard line.count <= 65536, let event = try? json.decode(Event.self, from: line) else { continue }
                let timestamp = event.time.map { Date(timeIntervalSince1970: $0 / 1000) } ?? modified
                switch event.type {
                case "session":
                    guard event.delegationDepth ?? 0 == 0, let raw = event.id,
                          raw == key.uuidString.lowercased() || raw == "session-" + key.uuidString.lowercased()
                    else { return nil }
                    directory = event.cwd
                    validated = true
                case "session/title": title = event.data?.title
                case "turn/start":
                    phase = .running
                    started = timestamp
                    token = String(timestamp.timeIntervalSince1970)
                case "approval/request", "permission/request":
                    phase = .approval
                    token = String(timestamp.timeIntervalSince1970)
                case "approval/response", "permission/response", "tool/result", "step/start":
                    if phase == .approval { phase = .running }
                case "turn/end":
                    phase = event.data?.reason?.kind == "completed" ? .completed : .interrupted
                default: break
                }
            }
            guard partial.count < 16 * 1024 * 1024 else { throw WorkspaceError.unavailable }
        }
        if reader !== input {
            decoder.waitUntilExit()
            guard decoder.terminationStatus == 0, partial.isEmpty else { throw WorkspaceError.unavailable }
        }
        guard validated, let phase else { return nil }
        return AgentConversation(app: .dsh, key: key, title: title, directory: directory,
                                 phase: phase, turn: token, updated: modified, started: started)
    }
}
