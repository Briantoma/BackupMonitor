import AppKit

/// Reads DaVinci Resolve's render queue every 2 s while Resolve is open, through the `fuscript`
/// tool inside Resolve's own bundle. Read-only: the script only lists the queue. Resolve answers
/// only when its preference "External scripting using" allows local scripts (Studio).
final class ResolveReader {
    static let bundleID = "com.blackmagic-design.DaVinciResolve"
    static let interval: TimeInterval = 2

    private let queue = DispatchQueue(label: "resolve-queue")
    private var isReading = false
    private var lastRead = Date.distantPast
    private lazy var scriptURL: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BackupMonitor-resolve-queue.lua")
        try? ResolveRender.script.write(to: url, atomically: true, encoding: .utf8)
        return url
    }()

    /// The running Resolve's script tool, nil when Resolve isn't open.
    private var tool: URL? {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == Self.bundleID }),
              let bundle = app.bundleURL else { return nil }
        let url = bundle.appendingPathComponent("Contents/Libraries/Fusion/fuscript")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    var isResolveOpen: Bool { tool != nil }

    /// Calls back on the main thread with the queue, or nil when Resolve didn't answer.
    func read(now: Date, _ done: @escaping ((rendering: Bool, jobs: [ResolveRender])?) -> Void) {
        guard !isReading, now.timeIntervalSince(lastRead) >= Self.interval, let tool else { return }
        isReading = true
        lastRead = now
        let script = scriptURL
        queue.async { [weak self] in
            let result = Self.run(tool, script).flatMap(ResolveRender.parse)
            DispatchQueue.main.async {
                self?.isReading = false
                done(result)
            }
        }
    }

    private static func run(_ tool: URL, _ script: URL) -> String? {
        let process = Process()
        process.executableURL = tool
        process.arguments = ["-l", "lua", script.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // A Resolve busy loading a project can keep the tool waiting: give up after 5 s.
        let deadline = DispatchTime.now() + 5
        DispatchQueue.global().asyncAfter(deadline: deadline) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}
