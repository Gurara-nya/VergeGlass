import Foundation
import Yams

enum StandalonePaths {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/VergeGlass", isDirectory: true)
    static let data = root.appendingPathComponent("Library", isDirectory: true)
    static let runtime = root.appendingPathComponent("Runtime", isDirectory: true)
    static let socket = runtime.appendingPathComponent("core.sock").path
    static let geoFiles = ["Country.mmdb", "ASN.mmdb", "geoip.dat", "geosite.dat"]

    static func createPrivate(_ url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attributes = try fm.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw RuntimeFailure("独立数据目录不是当前用户的普通目录。")
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    static func save(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

extension ProfileManager {
    private var standaloneConfig: URL { baseDirectory.appendingPathComponent("active.json") }
    private var choicesFile: URL { baseDirectory.appendingPathComponent("choices.json") }

    private func readYAML(_ url: URL) throws -> RuntimeConfig.Object {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.size] as? NSNumber)?.intValue ?? Int.max < 24 * 1024 * 1024 else {
            throw RuntimeFailure("配置不是普通文件或文件过大。")
        }
        let raw = try String(contentsOf: url, encoding: .utf8)
        let resolver = Resolver.default.removing(.timestamp)
        guard let object = try? Yams.load(yaml: raw, resolver) as? RuntimeConfig.Object else {
            throw RuntimeFailure("无法读取 YAML 配置，请检查格式和重复字段。")
        }
        return object
    }

    func standaloneSource() throws -> Data {
        if FileManager.default.fileExists(atPath: standaloneConfig.path) {
            let data = try Data(contentsOf: standaloneConfig)
            _ = try RuntimeConfig.object(data)
            return data
        }
        let materialized = baseDirectory.appendingPathComponent("clash-verge.yaml")
        if FileManager.default.fileExists(atPath: materialized.path) {
            return try RuntimeConfig.json(readYAML(materialized))
        }
        if let uid = loadProfiles().currentUID { return try standaloneProfile(uid: uid, current: nil) }
        // A fresh install can import its first subscription with the controller already alive.
        return try RuntimeConfig.json(["mode": "rule", "mixed-port": 7897, "rules": ["MATCH,DIRECT"]])
    }

    func standaloneProfile(uid: String, current: Data?) throws -> Data {
        guard let profile = loadProfiles().profiles.first(where: { $0.uid == uid }) else {
            throw ProfileManagerError.profileNotFound(uid)
        }
        var object = try readYAML(fileURL(for: profile))
        try applyOverrides(for: uid, to: &object)
        guard object["proxies"] != nil || object["proxy-providers"] != nil || object["rules"] != nil else {
            throw RuntimeFailure("配置缺少代理或规则。")
        }
        if let current {
            let base = try RuntimeConfig.object(current)
            for key in ["mode", "log-level", "ipv6", "allow-lan", "tun", "mixed-port"] {
                if let value = base[key] { object[key] = value }
            }
            object["allow-lan"] = base["allow-lan"] as? Bool ?? false
            if object["dns"] == nil { object["dns"] = base["dns"] }
        }
        return try RuntimeConfig.json(object)
    }

    /// Resolve declarative Verge overrides locally. Keep script files as data only.
    private func applyOverrides(for uid: String, to config: inout RuntimeConfig.Object) throws {
        typealias Object = RuntimeConfig.Object
        let index = try readYAML(baseDirectory.appendingPathComponent("profiles.yaml"))
        let items = index["items"] as? [Object] ?? []
        let entry = items.first { $0["uid"] as? String == uid }
        let options = entry?["option"] as? Object ?? [:]

        func file(_ id: String?) throws -> Object? {
            guard let id, let record = items.first(where: { $0["uid"] as? String == id }),
                  let name = record["file"] as? String, !name.contains("/"), !name.hasPrefix("."),
                  name.hasSuffix(".yaml") || name.hasSuffix(".yml") else { return nil }
            let url = baseDirectory.appendingPathComponent("profiles").appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path),
                  let content = try? String(contentsOf: url, encoding: .utf8),
                  content.split(separator: "\n").contains(where: { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") && $0.contains(":") })
            else { return nil }
            return try readYAML(url)
        }
        func merge(_ target: inout Object, _ patch: Object) {
            for (key, value) in patch {
                if var old = target[key] as? Object, let more = value as? Object {
                    merge(&old, more)
                    target[key] = old
                } else { target[key] = value }
            }
        }
        if let global = try file("Merge") { merge(&config, global) }
        if let local = try file(options["merge"] as? String) { merge(&config, local) }
        for (option, key) in [("rules", "rules"), ("proxies", "proxies"), ("groups", "proxy-groups")] {
            guard let change = try file(options[option] as? String) else { continue }
            let addFirst = change["prepend"] as? [Any] ?? []
            let last = change["append"] as? [Any] ?? []
            let deleted = Set(change["delete"] as? [String] ?? [])
            guard !addFirst.isEmpty || !last.isEmpty || !deleted.isEmpty else { continue }
            let kept = (config[key] as? [Any] ?? []).filter {
                let name = ($0 as? Object)?["name"] as? String ?? ($0 as? String ?? "")
                return !deleted.contains(name)
            }
            config[key] = addFirst + kept + last
        }
    }

    func saveStandalone(_ source: Data, uid: String? = nil) throws {
        try StandalonePaths.createPrivate(baseDirectory)
        let clean = try RuntimeConfig.object(source).filter { RuntimeConfig.topLevel.contains($0.key) }
        let data = try RuntimeConfig.json(clean)
        let old = try? Data(contentsOf: standaloneConfig)
        try StandalonePaths.save(data, to: standaloneConfig)
        if let uid {
            do { try setCurrentUID(uid) }
            catch {
                if let old { try? StandalonePaths.save(old, to: standaloneConfig) }
                else { try? FileManager.default.removeItem(at: standaloneConfig) }
                throw error
            }
        }
    }

    func selections(for uid: String? = nil) -> [String: String] {
        if let data = try? Data(contentsOf: choicesFile),
           let saved = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            return saved[uid ?? loadProfiles().currentUID ?? ""] ?? [:]
        }
        return [:]
    }

    func saveSelections(_ choices: [String: String], for uid: String) throws {
        var all = (try? JSONDecoder().decode([String: [String: String]].self,
                                             from: Data(contentsOf: choicesFile))) ?? [:]
        all[uid] = choices
        try StandalonePaths.save(JSONEncoder().encode(all), to: choicesFile)
    }

    func captureSelections() throws {
        let index = try readYAML(baseDirectory.appendingPathComponent("profiles.yaml"))
        for item in index["items"] as? [RuntimeConfig.Object] ?? [] {
            guard let uid = item["uid"] as? String, let selections = item["selected"] as? [RuntimeConfig.Object] else { continue }
            var choices: [String: String] = [:]
            for pair in selections {
                if let name = pair["name"] as? String, let now = pair["now"] as? String { choices[name] = now }
            }
            if !choices.isEmpty { try saveSelections(choices, for: uid) }
        }
    }
}

/// Copy a complete profile library before a single same-volume swap. The original
/// installation is never used as a destination and its live database is not copied.
actor VergeMigration {
    let source: URL
    let destination: URL

    init(source: URL = ProfileManager.defaultClashVergeDirectory, destination: URL = StandalonePaths.data) {
        self.source = source
        self.destination = destination
    }

    struct Import: Sendable {
        let staging: URL
        let sourceConfig: Data
        let count: Int
    }

    func prepare() async throws -> Import {
        let fm = FileManager.default
        let root = destination.deletingLastPathComponent()
        try StandalonePaths.createPrivate(root)
        let staging = root.appendingPathComponent(".import-\(UUID().uuidString)")
        try StandalonePaths.createPrivate(staging)
        do {
            func copy(_ relative: String) throws {
                let from = source.appendingPathComponent(relative)
                let to = staging.appendingPathComponent(relative)
                let attrs = try fm.attributesOfItem(atPath: from.path)
                guard attrs[.type] as? FileAttributeType == .typeRegular,
                      (attrs[.size] as? NSNumber)?.intValue ?? Int.max <= 128 * 1024 * 1024 else {
                    throw RuntimeFailure("迁移遇到链接、特殊文件或过大的文件，已取消。")
                }
                try StandalonePaths.save(Data(contentsOf: from), to: to)
            }
            try copy("profiles.yaml")
            let directory = source.appendingPathComponent("profiles")
            guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw RuntimeFailure("订阅目录不是普通目录。")
            }
            try StandalonePaths.createPrivate(staging.appendingPathComponent("profiles"))
            for file in try fm.contentsOfDirectory(atPath: directory.path) where !file.hasPrefix(".") {
                if ["yaml", "yml", "js", "json", "txt"].contains((file as NSString).pathExtension.lowercased()) {
                    try copy("profiles/" + file)
                }
            }
            for file in ["config.yaml", "clash-verge.yaml", "dns_config.yaml"] + StandalonePaths.geoFiles
            where fm.fileExists(atPath: source.appendingPathComponent(file).path) {
                try copy(file)
            }
            let manager = ProfileManager(baseDirectory: staging)
            let snapshot = await manager.loadProfiles()
            guard !snapshot.profiles.isEmpty,
                  Set(snapshot.profiles.map(\.uid)).count == snapshot.profiles.count,
                  snapshot.profiles.allSatisfy({ fm.fileExists(atPath: staging.appendingPathComponent("profiles/" + $0.file).path) }),
                  snapshot.currentUID == nil || snapshot.profiles.contains(where: { $0.uid == snapshot.currentUID }) else {
                throw RuntimeFailure("订阅清单为空、重复或文件不完整，未替换现有数据。")
            }
            guard try Data(contentsOf: source.appendingPathComponent("profiles.yaml")) ==
                Data(contentsOf: staging.appendingPathComponent("profiles.yaml")) else {
                throw RuntimeFailure("Clash Verge 正在更新配置，请稍后重试。")
            }
            let config = try await manager.standaloneSource()
            try await manager.saveStandalone(config)
            try await manager.captureSelections()
            return Import(staging: staging, sourceConfig: config, count: snapshot.profiles.count)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    func commit(_ prepared: Import) throws -> URL? {
        let fm = FileManager.default
        if !fm.fileExists(atPath: destination.path) {
            try fm.moveItem(at: prepared.staging, to: destination)
            return nil
        }
        guard renamex_np(prepared.staging.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
            throw RuntimeFailure("无法切换资料库，原配置保持不变。")
        }
        let backup = destination.deletingLastPathComponent().appendingPathComponent("Backup-\(UUID().uuidString)")
        do { try fm.moveItem(at: prepared.staging, to: backup); return backup }
        catch { return prepared.staging }
    }
}
