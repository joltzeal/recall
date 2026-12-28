import Darwin
import Foundation
import RecallContracts

/// argv is built without shell expansion. Each profile describes a read-only
/// subset of the system binary, including the bounds of sampling commands.
private struct SystemCommand: Sendable {
    let executable: String
    let usage: String
    let acceptsFile: Bool
    let accepts: @Sendable ([String]) -> Bool

    init(_ executable: String, _ usage: String = "", file: Bool = false,
         accepts: @escaping @Sendable ([String]) -> Bool = { $0.isEmpty }) {
        self.executable = executable
        self.usage = usage
        self.acceptsFile = file
        self.accepts = accepts
    }

    static let catalog: [String: SystemCommand] = [
        "wc": SystemCommand("/usr/bin/wc", "可组合 -l -w -c", file: true) {
            $0.allSatisfy { ["-l", "-w", "-c"].contains($0) }
        },
        "head": SystemCommand("/usr/bin/head", "-n 行数", file: true, accepts: lineCount),
        "tail": SystemCommand("/usr/bin/tail", "-n 行数", file: true, accepts: lineCount),
        "sort": SystemCommand("/usr/bin/sort", "可组合 -n -r -f -u", file: true) {
            $0.allSatisfy { ["-n", "-r", "-f", "-u"].contains($0) }
        },
        "uniq": SystemCommand("/usr/bin/uniq", "可选 -c、-d 或 -u", file: true) {
            $0.isEmpty || $0 == ["-c"] || $0 == ["-d"] || $0 == ["-u"]
        },
        "grep": SystemCommand("/usr/bin/grep", "[-n] [-i] [-c] -F -e 文字", file: true) {
            $0.count >= 3 && $0.dropLast(3).allSatisfy { ["-n", "-i", "-c"].contains($0) }
                && $0.suffix(3).prefix(2) == ["-F", "-e"]
        },
        "df": SystemCommand("/bin/df", "[-k|-h|-H] / 或 /System/Volumes/Data") { args in
            args.count == 2 && ["-k", "-h", "-H"].contains(args[0]) && ["/", "/System/Volumes/Data"].contains(args[1])
        },
        "sw_vers": SystemCommand("/usr/bin/sw_vers", "[-productVersion|-buildVersion]") {
            $0.isEmpty || $0 == ["-productVersion"] || $0 == ["-buildVersion"]
        },
        "uptime": SystemCommand("/usr/bin/uptime"),
        "vm_stat": SystemCommand("/usr/bin/vm_stat"),
        "arch": SystemCommand("/usr/bin/arch"),
        "pmset": SystemCommand("/usr/bin/pmset", "-g batt 或 -g custom") {
            $0 == ["-g", "batt"] || $0 == ["-g", "custom"]
        },
        "sysctl": SystemCommand("/usr/sbin/sysctl", "-n 加一个或多个 hw.memsize hw.logicalcpu hw.physicalcpu hw.pagesize hw.ncpu machdep.cpu.brand_string vm.swapusage kern.boottime") {
            $0.first == "-n" && $0.count > 1 && $0.dropFirst().allSatisfy {
                ["hw.memsize", "hw.logicalcpu", "hw.physicalcpu", "hw.pagesize", "hw.ncpu",
                 "machdep.cpu.brand_string", "vm.swapusage", "kern.boottime"].contains($0)
            }
        },
        "uname": SystemCommand("/usr/bin/uname", "可组合 -s -r -m -p") {
            $0.allSatisfy { ["-s", "-r", "-m", "-p"].contains($0) }
        },
        "date": SystemCommand("/bin/date", "[-u] [ +格式 ]") { args in
            let format = args.dropFirst(args.first == "-u" ? 1 : 0)
            return format.isEmpty || (format.count == 1 && format.first?.hasPrefix("+") == true)
        },
        "getconf": SystemCommand("/usr/bin/getconf", "PAGESIZE 或 ARG_MAX 或 OPEN_MAX") {
            $0.count == 1 && ["PAGESIZE", "ARG_MAX", "OPEN_MAX"].contains($0[0])
        },
        "ps": SystemCommand("/bin/ps", "-A -o 逗号分隔的 pid,ppid,%cpu,%mem,rss,vsz,state,etime") {
            guard $0.count == 3, $0.prefix(2) == ["-A", "-o"] else { return false }
            let fields = $0[2].split(separator: ",", omittingEmptySubsequences: false)
            return fields.count <= 8 && fields.allSatisfy { ["pid","ppid","%cpu","%mem","rss","vsz","state","etime"].contains($0) }
        },
        "top": SystemCommand("/usr/bin/top", "-l 采样次数(1-10) -n 行数(1-30) -o cpu或mem -stats pid,cpu,mem,state") { args in
            guard args.count == 8, args[0] == "-l", args[2] == "-n", args[4] == "-o", args[6] == "-stats",
                  let samples = Int(args[1]), let rows = Int(args[3]) else { return false }
            return (1...10).contains(samples) && (1...30).contains(rows) && ["cpu","mem"].contains(args[5])
                && args[7] == "pid,cpu,mem,state"
        },
        "iostat": SystemCommand("/usr/sbin/iostat", "-w 间隔秒数(1-5) -c 次数(1-20)") { args in
            guard args.count == 4, args[0] == "-w", args[2] == "-c",
                  let interval = Int(args[1]), let count = Int(args[3]) else { return false }
            return (1...5).contains(interval) && (1...20).contains(count)
        }
    ]

    static func lineCount(_ args: [String]) -> Bool {
        guard args.count == 2, args[0] == "-n", let count = Int(args[1]) else { return false }
        return (1...1000).contains(count)
    }
}

extension AssistantEnvironment {
    package static func commandOptions(files: Bool) -> String {
        SystemCommand.catalog.keys.sorted().compactMap { name in
            guard let command = SystemCommand.catalog[name] else { return nil }
            if command.acceptsFile { return files ? name + "（需 ref）" + command.usage : nil }
            return command.usage.isEmpty ? name : name + " " + command.usage
        }.joined(separator: "；")
    }

    package static func command(_ name: String, argument: String) async throws -> String {
        try await runCommand(name, arguments: argument.split(separator: " ").map(String.init), timeout: 5) { _ in }
    }

    package static func runCommand(_ name: String, arguments: [String], timeout: Int, input: FileHandle? = nil,
                                   progress: @escaping @Sendable (String) async -> Void) async throws -> String {
        guard let specification = SystemCommand.catalog[name], arguments.count <= 16,
              arguments.allSatisfy({ $0.utf8.count <= 128 && !$0.contains(where: \.isNewline) && !$0.contains("\0") }),
              specification.acceptsFile == (input != nil), specification.accepts(arguments), (1...60).contains(timeout) else {
            throw WorkspaceError.invalid(L10n.text("命令或参数超出授权范围，可用 inspect_environment 核对。"))
        }
        try Task.checkCancellation()
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: specification.executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = input ?? FileHandle.nullDevice
        process.standardError = stderr
        process.standardOutput = stdout
        var output = try CommandStream(stdout)
        var error = try CommandStream(stderr)
        do { try process.run() }
        catch { throw WorkspaceError.invalid(L10n.text("无法启动系统命令。")) }
        defer {
            if process.isRunning {
                process.terminate()
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        let deadline = ContinuousClock.now + .seconds(timeout)
        var publish = ContinuousClock.now
        repeat {
            try Task.checkCancellation()
            guard .now < deadline else { throw WorkspaceError.invalid(L10n.text("系统命令超时，已停止。")) }
            try output.drain()
            try error.drain()
            if .now >= publish, output.changed || error.changed {
                await progress(output.text + error.diagnostic)
                output.changed = false
                error.changed = false
                publish = .now + .milliseconds(120)
            }
            if !process.isRunning { break }
            try await Task.sleep(for: .milliseconds(35))
        } while true
        try output.drain()
        try error.drain()
        try Task.checkCancellation()
        let result = output.text + error.diagnostic
        if name == "grep", process.terminationStatus == 1 {
            return result.isEmpty ? "没有匹配的行。" : result
        }
        guard process.terminationStatus == 0 else {
            throw WorkspaceError.invalid(L10n.text("退出码 %@ ", "\(process.terminationStatus)") + String(result.prefix(1024)))
        }
        return result.isEmpty ? "退出码 0，未产生输出。" : result
    }
}

private struct CommandStream {
    let fd: Int32
    var data = Data()
    var changed = false
    var truncated = false

    init(_ pipe: Pipe) throws {
        fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw WorkspaceError.unavailable }
    }

    mutating func drain() throws {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count == 0 || (count < 0 && errno == EAGAIN) { return }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw WorkspaceError.unavailable }
            let available = 12_288 - data.count
            if available > 0 {
                data.append(contentsOf: buffer.prefix(min(count, available)))
                changed = true
            }
            if count > available { truncated = true }
        }
    }

    var text: String {
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            + (truncated ? "\n（输出已截断）" : "")
    }

    var diagnostic: String { data.isEmpty ? "" : "\n标准错误\n" + text }
}

/// A pool belongs to one model interaction. Handles cannot address another
/// run's processes or existing macOS PIDs.
package actor AssistantProcesses {
    private struct Job {
        let task: Task<Void, Never>
        var output = ""
        var finished = false
    }
    private var jobs = [String: Job]()

    package init() {}

    package func start(name: String, arguments: [String], timeout: Int,
                       progress: @escaping @Sendable (String) async -> Void) throws -> String {
        guard jobs.values.filter({ !$0.finished }).count < 2 else {
            throw WorkspaceError.invalid(L10n.text("已有两个活动进程，请先读取结果或停止进程。"))
        }
        let id = UUID().uuidString
        let task = Task {
            do {
                let value = try await AssistantEnvironment.runCommand(name, arguments: arguments, timeout: timeout) { value in
                    await self.update(id, output: value)
                    await progress(value)
                }
                update(id, output: "已结束 · 退出码 0\n" + value)
            } catch is CancellationError {
                update(id, output: "已停止")
            } catch {
                update(id, output: L10n.text("执行失败 · ") + ((error as? WorkspaceError)?.errorDescription ?? L10n.text("系统命令不可用")))
            }
            jobs[id]?.finished = true
        }
        jobs[id] = Job(task: task)
        return id
    }

    private func update(_ id: String, output: String) { jobs[id]?.output = output }

    package func output(_ id: String, stop: Bool) async throws -> String {
        guard let job = jobs[id] else { throw WorkspaceError.invalid(L10n.text("无此任务的进程编号。")) }
        if stop {
            job.task.cancel()
            await job.task.value
        } else if !job.finished {
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(50))
                if jobs[id]?.finished == true { break }
            }
        }
        guard let current = jobs[id] else { throw WorkspaceError.unavailable }
        return (current.finished ? "" : "运行中\n") + current.output
    }

    package func shutdown() async {
        for job in jobs.values { job.task.cancel() }
        for job in jobs.values { await job.task.value }
        jobs.removeAll()
    }
}
