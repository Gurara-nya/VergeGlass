import Foundation

/// Only the owning process can command the helper. No executable paths, shell
/// commands, environment overrides or user-specified controller addresses cross IPC.
@objc(VGHelperService) protocol HelperService {
    func perform(_ request: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
    func begin(_ path: String, identifier: String)
    func end(_ identifier: String)
}

@objc(VGHelperEvents) protocol HelperEvents {
    func receive(_ identifier: String, data: Data?, failure: String?)
}

struct HelperMessage: Codable, Sendable {
    enum Action: String, Codable { case start, stop, api, ping }
    let action: Action
    var method: String = ""
    var path: String = ""
    var body: Data? = nil
    var port: Int = 0
    var timeout: Double = 8
}

enum HelperPaths {
    static let label = "dev.vergeglass.tun"
    static let binaryDirectory = "/Library/PrivilegedHelperTools/dev.vergeglass.tun"
    static let plist = "/Library/LaunchDaemons/dev.vergeglass.tun.plist"
    static let runtime = "/var/db/dev.vergeglass.tun"
    static let socket = runtime + "/control.sock"
}

enum ManagedProcess {
    static func launch(executable: URL, home: URL, config: Data, validating: Bool = false) throws -> Process {
        let file = home.appendingPathComponent(validating ? "candidate.json" : "runtime.json")
        try config.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let task = Process()
        task.executableURL = executable
        task.currentDirectoryURL = home
        task.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        task.arguments = (validating ? ["-t"] : []) + ["-d", home.path, "-f", file.path]
        // A normal user session gets a supervisor too. If the UI is force-quit
        // the supervisor tears down its own child instead of leaving a stale port.
        let supervisor = executable.deletingLastPathComponent().appendingPathComponent("VergeGlassHelper")
        if !validating && geteuid() != 0 && FileManager.default.isExecutableFile(atPath: supervisor.path) {
            task.executableURL = supervisor
            task.arguments = ["--supervise"]
        }
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        return task
    }

    static func stop(_ task: Process?) {
        guard let task, task.isRunning else { return }
        task.terminate()
        for _ in 0..<75 {
            if !task.isRunning { return }
            usleep(40_000)
        }
        if task.isRunning { kill(task.processIdentifier, SIGKILL) }
        task.waitUntilExit()
    }

    static func validate(executable: URL, home: URL, config: Data) throws {
        let task = try launch(executable: executable, home: home, config: config, validating: true)
        defer { try? FileManager.default.removeItem(at: home.appendingPathComponent("candidate.json")) }
        for _ in 0..<400 {
            if !task.isRunning { break }
            usleep(50_000)
        }
        guard !task.isRunning else {
            stop(task)
            throw RuntimeFailure("校验超时，请检查规则提供器和地理数据库。")
        }
        guard task.terminationStatus == 0 else {
            throw RuntimeFailure("Mihomo 未通过配置校验，请检查订阅、规则和地理数据库。")
        }
    }
}
