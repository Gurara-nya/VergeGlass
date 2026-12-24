import Foundation

// MARK: - Subscription Models

public enum ProfileKind: String, Codable, Equatable, Sendable {
    case remote
    case local

    public var displayTitle: String {
        switch self {
        case .remote: return "远程订阅"
        case .local: return "本地配置"
        }
    }
}

public struct SubscriptionUserInfo: Codable, Equatable, Sendable {
    public var upload: Int64
    public var download: Int64
    public var total: Int64
    public var expire: TimeInterval?

    public init(upload: Int64 = 0, download: Int64 = 0, total: Int64 = 0, expire: TimeInterval? = nil) {
        self.upload = upload
        self.download = download
        self.total = total
        self.expire = expire
    }

    public var used: Int64 {
        max(0, upload + download)
    }

    public var remaining: Int64 {
        max(0, total - used)
    }

    public var usageFraction: Double {
        guard total > 0 else { return 0 }
        return min(max(Double(used) / Double(total), 0), 1)
    }

    public var expireDate: Date? {
        guard let expire, expire > 0 else { return nil }
        return Date(timeIntervalSince1970: expire)
    }

    public var daysUntilExpire: Int? {
        guard let expireDate else { return nil }
        let seconds = expireDate.timeIntervalSinceNow
        return Int(ceil(seconds / 86400.0))
    }

    /// Parses standard `Subscription-Userinfo: upload=...; download=...; total=...; expire=...` header.
    public static func parse(header: String) -> SubscriptionUserInfo? {
        var upload: Int64 = 0
        var download: Int64 = 0
        var total: Int64 = 0
        var expire: TimeInterval?
        var foundAny = false

        let parts = header.components(separatedBy: ";")
        for part in parts {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let valStr = kv[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let num = Double(valStr) else { continue }
            switch key {
            case "upload":
                upload = Int64(num)
                foundAny = true
            case "download":
                download = Int64(num)
                foundAny = true
            case "total":
                total = Int64(num)
                foundAny = true
            case "expire":
                expire = num > 0 ? num : nil
                foundAny = true
            default:
                break
            }
        }
        return foundAny ? SubscriptionUserInfo(upload: upload, download: download, total: total, expire: expire) : nil
    }
}

public struct SubscriptionProfile: Identifiable, Equatable, Sendable {
    public let uid: String
    public var type: ProfileKind
    public var name: String
    public var file: String
    public var url: String?
    public var updatedAt: Date?
    public var userInfo: SubscriptionUserInfo?
    public var updateIntervalMinutes: Int
    public var allowAutoUpdate: Bool
    public var useProxyForUpdate: Bool
    public var nodeCount: Int?

    public var id: String { uid }
}

public struct ProfilesSnapshot: Sendable {
    public let currentUID: String?
    public let profiles: [SubscriptionProfile]
}

public enum ProfileManagerError: LocalizedError, Sendable {
    case invalidURL(String)
    case profileNotFound(String)
    case missingSubscriptionURL
    case downloadFailed(String)
    case fileMissing(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "订阅链接格式无效：\(url)"
        case .profileNotFound(let uid):
            return "未找到配置项：\(uid)"
        case .missingSubscriptionURL:
            return "该配置没有远程订阅链接，无法在线更新。"
        case .downloadFailed(let msg):
            return "拉取订阅失败：\(msg)"
        case .fileMissing(let path):
            return "配置文件不存在：\(path)"
        }
    }
}

// MARK: - Block-Preserving Clash Verge Profile Manager

public actor ProfileManager {
    public let baseDirectory: URL
    private let fm = FileManager.default
    private var nodeCountCache: [String: (modTime: TimeInterval, size: Int64, count: Int)] = [:]

    public static var defaultClashVergeDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.clash-verge-rev.clash-verge-rev", isDirectory: true)
    }

    public init(baseDirectory: URL = ProfileManager.defaultClashVergeDirectory) {
        self.baseDirectory = baseDirectory
    }

    private var profilesYAMLURL: URL {
        baseDirectory.appendingPathComponent("profiles.yaml")
    }

    private var profilesDirURL: URL {
        baseDirectory.appendingPathComponent("profiles", isDirectory: true)
    }

    private var mergedRuntimeYAMLURL: URL {
        baseDirectory.appendingPathComponent("clash-verge.yaml")
    }

    public func fileURL(for profile: SubscriptionProfile) -> URL {
        profilesDirURL.appendingPathComponent(profile.file)
    }

    // MARK: - Read Profiles

    public func loadProfiles() -> ProfilesSnapshot {
        let doc = readRawDocument()
        var result: [SubscriptionProfile] = []

        for item in doc.items {
            guard let parsed = parseProfileItem(item.rawLines) else { continue }
            var enriched = parsed
            let filePath = profilesDirURL.appendingPathComponent(parsed.file)
            enriched.nodeCount = cachedNodeCount(for: filePath, key: parsed.file)
            result.append(enriched)
        }

        return ProfilesSnapshot(currentUID: doc.currentUID, profiles: result)
    }

    private func cachedNodeCount(for fileURL: URL, key: String) -> Int? {
        guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
              let modDate = attrs[.modificationDate] as? Date,
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value else {
            nodeCountCache.removeValue(forKey: key)
            return nil
        }
        let modTime = modDate.timeIntervalSince1970
        if let hit = nodeCountCache[key], hit.modTime == modTime, hit.size == fileSize {
            return hit.count
        }
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return nil
        }
        let count = YAMLConfigMerger.countProxies(in: text)
        nodeCountCache[key] = (modTime, fileSize, count)
        return count
    }

    // MARK: - Import / Create / Update / Edit / Delete

    public func importRemoteProfile(
        name: String?,
        urlString: String,
        updateIntervalMinutes: Int = 1440,
        useProxy: Bool = false,
        localProxyPort: Int? = nil
    ) async throws -> SubscriptionProfile {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL), url.scheme == "http" || url.scheme == "https" else {
            throw ProfileManagerError.invalidURL(trimmedURL)
        }

        let fetched = try await downloadSubscription(
            url: url,
            preferProxy: useProxy,
            localProxyPort: localProxyPort
        )
        try YAMLConfigMerger.validateClashYAML(fetched.yaml)

        let uid = generateUID(prefix: "R")
        let fileName = "\(uid).yaml"
        try ensureProfilesDir()
        try fetched.yaml.write(
            to: profilesDirURL.appendingPathComponent(fileName),
            atomically: true,
            encoding: .utf8
        )

        let resolvedName: String = {
            let manual = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !manual.isEmpty { return manual }
            if let headerName = fetched.suggestedName, !headerName.isEmpty { return headerName }
            return url.host ?? "新订阅"
        }()

        let interval = max(15, updateIntervalMinutes > 0 ? updateIntervalMinutes : (fetched.suggestedIntervalMinutes ?? 1440))
        let now = Date()
        let profile = SubscriptionProfile(
            uid: uid,
            type: .remote,
            name: resolvedName,
            file: fileName,
            url: trimmedURL,
            updatedAt: now,
            userInfo: fetched.userInfo,
            updateIntervalMinutes: interval,
            allowAutoUpdate: true,
            useProxyForUpdate: useProxy,
            nodeCount: YAMLConfigMerger.countProxies(in: fetched.yaml)
        )

        var doc = readRawDocument()
        doc.items.append(RawItemBlock(uid: uid, rawLines: serializeProfileItem(profile, existingLines: nil)))
        try writeRawDocument(doc)
        return profile
    }

    public func updateRemoteProfile(
        uid: String,
        localProxyPort: Int? = nil
    ) async throws -> SubscriptionProfile {
        var doc = readRawDocument()
        guard let index = doc.items.firstIndex(where: { $0.uid == uid }),
              var profile = parseProfileItem(doc.items[index].rawLines) else {
            throw ProfileManagerError.profileNotFound(uid)
        }
        guard profile.type == .remote, let rawURL = profile.url, let url = URL(string: rawURL) else {
            throw ProfileManagerError.missingSubscriptionURL
        }

        let fetched = try await downloadSubscription(
            url: url,
            preferProxy: profile.useProxyForUpdate,
            localProxyPort: localProxyPort
        )
        try YAMLConfigMerger.validateClashYAML(fetched.yaml)

        try ensureProfilesDir()
        try fetched.yaml.write(
            to: profilesDirURL.appendingPathComponent(profile.file),
            atomically: true,
            encoding: .utf8
        )

        profile.updatedAt = Date()
        if let info = fetched.userInfo {
            profile.userInfo = info
        }
        profile.nodeCount = YAMLConfigMerger.countProxies(in: fetched.yaml)

        doc.items[index].rawLines = serializeProfileItem(profile, existingLines: doc.items[index].rawLines)
        try writeRawDocument(doc)
        return profile
    }

    public func editProfile(
        uid: String,
        name: String,
        url: String?,
        updateIntervalMinutes: Int,
        allowAutoUpdate: Bool,
        useProxyForUpdate: Bool
    ) throws -> SubscriptionProfile {
        var doc = readRawDocument()
        guard let index = doc.items.firstIndex(where: { $0.uid == uid }),
              var profile = parseProfileItem(doc.items[index].rawLines) else {
            throw ProfileManagerError.profileNotFound(uid)
        }

        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty {
            profile.name = cleanName
        }
        if profile.type == .remote, let url {
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = URL(string: trimmed), parsed.scheme == "http" || parsed.scheme == "https" else {
                throw ProfileManagerError.invalidURL(trimmed)
            }
            profile.url = trimmed
        }
        profile.updateIntervalMinutes = max(15, updateIntervalMinutes)
        profile.allowAutoUpdate = allowAutoUpdate
        profile.useProxyForUpdate = useProxyForUpdate

        doc.items[index].rawLines = serializeProfileItem(profile, existingLines: doc.items[index].rawLines)
        try writeRawDocument(doc)
        return profile
    }

    public func deleteProfile(uid: String) throws {
        var doc = readRawDocument()
        guard let index = doc.items.firstIndex(where: { $0.uid == uid }),
              let profile = parseProfileItem(doc.items[index].rawLines) else {
            throw ProfileManagerError.profileNotFound(uid)
        }

        doc.items.remove(at: index)
        if doc.currentUID == uid {
            doc.currentUID = doc.items.compactMap { parseProfileItem($0.rawLines)?.uid }.first
        }
        try writeRawDocument(doc)

        let yamlFile = profilesDirURL.appendingPathComponent(profile.file)
        if fm.fileExists(atPath: yamlFile.path) {
            try? fm.removeItem(at: yamlFile)
        }
    }

    // MARK: - Merge & Activation

    public func buildMergedRuntimeYAML(
        for uid: String,
        liveConfig: CoreConfig?,
        socketPath: String
    ) throws -> String {
        let doc = readRawDocument()
        guard let item = doc.items.first(where: { $0.uid == uid }),
              let profile = parseProfileItem(item.rawLines) else {
            throw ProfileManagerError.profileNotFound(uid)
        }

        let profileFile = profilesDirURL.appendingPathComponent(profile.file)
        guard fm.fileExists(atPath: profileFile.path) else {
            throw ProfileManagerError.fileMissing(profileFile.path)
        }

        let profileYAML = try String(contentsOf: profileFile, encoding: .utf8)
        try YAMLConfigMerger.validateClashYAML(profileYAML)

        let baseYAML = (try? String(contentsOf: mergedRuntimeYAMLURL, encoding: .utf8))
            ?? (try? String(contentsOf: baseDirectory.appendingPathComponent("config.yaml"), encoding: .utf8))

        return YAMLConfigMerger.merge(
            profileYAML: profileYAML,
            runtimeBaseYAML: baseYAML,
            liveConfig: liveConfig,
            socketPath: socketPath
        )
    }

    func setCurrentUID(_ uid: String) throws {
        var doc = readRawDocument()
        guard doc.items.contains(where: { $0.uid == uid }) else { throw ProfileManagerError.profileNotFound(uid) }
        doc.currentUID = uid
        try writeRawDocument(doc)
    }

    public func persistActivatedProfile(uid: String, mergedYAML: String) throws {
        var doc = readRawDocument()
        doc.currentUID = uid
        try writeRawDocument(doc)
        try? mergedYAML.write(to: mergedRuntimeYAMLURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Smart Network Download (Direct <-> Local Proxy Auto-Fallback)

    private struct FetchedSubscription {
        let yaml: String
        let userInfo: SubscriptionUserInfo?
        let suggestedName: String?
        let suggestedIntervalMinutes: Int?
    }

    private func downloadSubscription(
        url: URL,
        preferProxy: Bool,
        localProxyPort: Int?
    ) async throws -> FetchedSubscription {
        let attempts: [Bool]
        if let port = localProxyPort, port > 0 {
            attempts = preferProxy ? [true, false] : [false, true]
        } else {
            attempts = [false]
        }

        var lastError: Error?
        for useLocalProxy in attempts {
            do {
                return try await performHTTPFetch(
                    url: url,
                    proxyPort: useLocalProxy ? localProxyPort : nil
                )
            } catch {
                lastError = error
            }
        }
        throw ProfileManagerError.downloadFailed(lastError?.localizedDescription ?? "未知网络错误")
    }

    private func performHTTPFetch(url: URL, proxyPort: Int?) async throws -> FetchedSubscription {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 30
        if let port = proxyPort, port > 0 {
            config.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: true,
                kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPPort as String: port,
                kCFNetworkProxiesHTTPSEnable as String: true,
                kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPSPort as String: port
            ]
        }

        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.setValue("clash-verge/v2.6.0", forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProfileManagerError.downloadFailed("服务器未返回有效的 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ProfileManagerError.downloadFailed("HTTP \(http.statusCode)")
        }
        guard let yaml = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            throw ProfileManagerError.downloadFailed("无法以 UTF-8 解码订阅内容")
        }

        // Case-insensitive HTTP header lookup
        var lowerHeaders: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            lowerHeaders[String(describing: k).lowercased()] = String(describing: v)
        }

        let userInfo = lowerHeaders["subscription-userinfo"].flatMap { SubscriptionUserInfo.parse(header: $0) }
        let suggestedName = lowerHeaders["content-disposition"].flatMap { Self.parseContentDispositionName($0) }
        let suggestedIntervalMinutes: Int? = lowerHeaders["profile-update-interval"]
            .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            .map { max(1, $0) * 60 }

        return FetchedSubscription(
            yaml: yaml,
            userInfo: userInfo,
            suggestedName: suggestedName,
            suggestedIntervalMinutes: suggestedIntervalMinutes
        )
    }

    private static func parseContentDispositionName(_ header: String) -> String? {
        // Match filename*=UTF-8''...
        if let range = header.range(of: "filename*=", options: .caseInsensitive) {
            var part = String(header[range.upperBound...])
            if let semi = part.firstIndex(of: ";") {
                part = String(part[..<semi])
            }
            if let tickRange = part.range(of: "''") {
                let encoded = String(part[tickRange.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if let decoded = encoded.removingPercentEncoding, !decoded.isEmpty {
                    return stripYAMLExtension(decoded)
                }
            }
        }
        // Match filename="..."
        if let range = header.range(of: "filename=", options: .caseInsensitive) {
            var part = String(header[range.upperBound...])
            if let semi = part.firstIndex(of: ";") {
                part = String(part[..<semi])
            }
            let cleaned = part.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if !cleaned.isEmpty {
                return stripYAMLExtension(cleaned.removingPercentEncoding ?? cleaned)
            }
        }
        return nil
    }

    private static func stripYAMLExtension(_ name: String) -> String {
        for ext in [".yaml", ".yml"] {
            if name.lowercased().hasSuffix(ext) {
                return String(name.dropLast(ext.count))
            }
        }
        return name
    }

    // MARK: - Block-Preserving profiles.yaml Read/Write

    private struct RawItemBlock {
        var uid: String
        var rawLines: [String]
    }

    private struct RawProfilesDocument {
        var preambleLines: [String]
        var currentUID: String?
        var items: [RawItemBlock]
    }

    private func ensureProfilesDir() throws {
        if !fm.fileExists(atPath: profilesDirURL.path) {
            try fm.createDirectory(at: profilesDirURL, withIntermediateDirectories: true)
        }
    }

    private func readRawDocument() -> RawProfilesDocument {
        guard let content = try? String(contentsOf: profilesYAMLURL, encoding: .utf8) else {
            return RawProfilesDocument(
                preambleLines: ["# Profiles Config for Clash Verge"],
                currentUID: nil,
                items: []
            )
        }

        let lines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")

        var preamble: [String] = []
        var currentUID: String?
        var items: [RawItemBlock] = []
        var inItems = false
        var activeLines: [String] = []
        var activeUID: String?

        func flushItem() {
            if let uid = activeUID {
                while activeLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    activeLines.removeLast()
                }
                items.append(RawItemBlock(uid: uid, rawLines: activeLines))
            }
            activeUID = nil
            activeLines.removeAll(keepingCapacity: true)
        }

        for line in lines {
            if !inItems {
                if line.hasPrefix("current:") {
                    let val = unquoteYAML(String(line.dropFirst("current:".count)))
                    currentUID = (val == "null" || val == "~" || val.isEmpty) ? nil : val
                } else if line.trimmingCharacters(in: .whitespaces) == "items:" {
                    inItems = true
                } else {
                    preamble.append(line)
                }
            } else {
                if line.hasPrefix("- uid:") {
                    flushItem()
                    activeUID = unquoteYAML(String(line.dropFirst("- uid:".count)))
                    activeLines = [line]
                } else if activeUID != nil {
                    activeLines.append(line)
                }
            }
        }
        flushItem()

        if preamble.isEmpty {
            preamble = ["# Profiles Config for Clash Verge"]
        }
        return RawProfilesDocument(preambleLines: preamble, currentUID: currentUID, items: items)
    }

    private func writeRawDocument(_ doc: RawProfilesDocument) throws {
        try ensureProfilesDir()
        var out: [String] = doc.preambleLines
        if out.last?.isEmpty == false {
            out.append("")
        }
        if let current = doc.currentUID, !current.isEmpty {
            out.append("current: \(current)")
        } else {
            out.append("current: null")
        }
        out.append("items:")
        for item in doc.items {
            out.append(contentsOf: item.rawLines)
        }
        let text = out.joined(separator: "\n") + "\n"
        try text.write(to: profilesYAMLURL, atomically: true, encoding: .utf8)
    }

    private func parseProfileItem(_ lines: [String]) -> SubscriptionProfile? {
        var uid = ""
        var typeStr = ""
        var name = ""
        var file = ""
        var url: String?
        var updatedEpoch: TimeInterval?

        var inExtra = false
        var inOption = false
        var upload: Int64 = 0
        var download: Int64 = 0
        var total: Int64 = 0
        var expire: TimeInterval?
        var hasExtra = false

        var updateInterval = 1440
        var allowAutoUpdate = true
        var useProxy = false

        for line in lines {
            if line.hasPrefix("- uid:") {
                uid = unquoteYAML(String(line.dropFirst("- uid:".count)))
                inExtra = false
                inOption = false
                continue
            }

            let indent = line.prefix(while: { $0 == " " }).count
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            if indent == 2 {
                inExtra = false
                inOption = false
                guard let (k, v) = splitKV(trimmed) else { continue }
                switch k {
                case "type": typeStr = unquoteYAML(v)
                case "name": name = unquoteYAML(v)
                case "file": file = unquoteYAML(v)
                case "url":
                    let clean = unquoteYAML(v)
                    url = (clean.isEmpty || clean == "null") ? nil : clean
                case "updated":
                    updatedEpoch = TimeInterval(unquoteYAML(v))
                case "extra":
                    inExtra = true
                case "option":
                    inOption = true
                default:
                    break
                }
            } else if indent >= 4 {
                guard let (k, v) = splitKV(trimmed) else { continue }
                let clean = unquoteYAML(v)
                if inExtra {
                    switch k {
                    case "upload":
                        if let n = Int64(clean) { upload = n; hasExtra = true }
                    case "download":
                        if let n = Int64(clean) { download = n; hasExtra = true }
                    case "total":
                        if let n = Int64(clean) { total = n; hasExtra = true }
                    case "expire":
                        if let n = TimeInterval(clean), n > 0 { expire = n; hasExtra = true }
                    default:
                        break
                    }
                } else if inOption {
                    switch k {
                    case "update_interval":
                        if let n = Int(clean), n > 0 { updateInterval = n }
                    case "allow_auto_update":
                        allowAutoUpdate = (clean.lowercased() == "true")
                    case "with_proxy":
                        useProxy = (clean.lowercased() == "true")
                    default:
                        break
                    }
                }
            }
        }

        guard let kind = ProfileKind(rawValue: typeStr.lowercased()), !uid.isEmpty,
              !file.isEmpty, file != ".", file != "..", !file.contains("/"), !file.contains("\0") else {
            return nil
        }

        let displayName = (name.isEmpty || name == "null") ? uid : name
        let userInfo = hasExtra ? SubscriptionUserInfo(upload: upload, download: download, total: total, expire: expire) : nil
        let updatedAt = updatedEpoch.map { Date(timeIntervalSince1970: $0) }

        return SubscriptionProfile(
            uid: uid,
            type: kind,
            name: displayName,
            file: file,
            url: url,
            updatedAt: updatedAt,
            userInfo: userInfo,
            updateIntervalMinutes: updateInterval,
            allowAutoUpdate: allowAutoUpdate,
            useProxyForUpdate: useProxy,
            nodeCount: nil
        )
    }

    /// Serializes a profile back into Clash Verge's `profiles.yaml` item format,
    /// preserving any Clash Verge enhancement links (`selected:`, `option.merge`, `option.script`, etc.).
    private func serializeProfileItem(_ profile: SubscriptionProfile, existingLines: [String]?) -> [String] {
        // Extract preserved Clash Verge sub-sections (`selected:` and extra `option:` subkeys)
        var preservedSelectedLines: [String] = []
        var preservedOptionExtras: [String] = []

        if let existingLines {
            var section: String = ""
            for line in existingLines {
                let indent = line.prefix(while: { $0 == " " }).count
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if indent == 2, !trimmed.hasPrefix("- "), let (k, _) = splitKV(trimmed) {
                    section = k
                    if k == "selected" {
                        preservedSelectedLines.append(line)
                    }
                } else if indent >= 2 && section == "selected" {
                    preservedSelectedLines.append(line)
                } else if indent >= 4 && section == "option" {
                    if let (k, _) = splitKV(trimmed),
                       !["update_interval", "allow_auto_update", "with_proxy"].contains(k) {
                        preservedOptionExtras.append(line)
                    }
                }
            }
        }

        var lines: [String] = [
            "- uid: \(profile.uid)",
            "  type: \(profile.type.rawValue)",
            "  name: \(quoteYAMLIfNeeded(profile.name))",
            "  file: \(profile.file)"
        ]
        if let url = profile.url, !url.isEmpty {
            lines.append("  url: \(quoteYAMLIfNeeded(url))")
        }
        if !preservedSelectedLines.isEmpty {
            lines.append(contentsOf: preservedSelectedLines)
        }
        if let info = profile.userInfo {
            lines.append("  extra:")
            lines.append("    upload: \(info.upload)")
            lines.append("    download: \(info.download)")
            lines.append("    total: \(info.total)")
            if let exp = info.expire, exp > 0 {
                lines.append("    expire: \(Int64(exp))")
            } else {
                lines.append("    expire: 0")
            }
        }
        let ts = Int64((profile.updatedAt ?? Date()).timeIntervalSince1970)
        lines.append("  updated: \(ts)")
        lines.append("  option:")
        lines.append("    update_interval: \(profile.updateIntervalMinutes)")
        lines.append("    allow_auto_update: \(profile.allowAutoUpdate ? "true" : "false")")
        if profile.useProxyForUpdate {
            lines.append("    with_proxy: true")
        }
        lines.append(contentsOf: preservedOptionExtras)

        return lines
    }

    private func splitKV(_ trimmedLine: String) -> (String, String)? {
        guard let idx = trimmedLine.firstIndex(of: ":") else { return nil }
        let key = String(trimmedLine[..<idx]).trimmingCharacters(in: .whitespaces)
        let val = String(trimmedLine[trimmedLine.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        return (key, val)
    }

    private func unquoteYAML(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2 else { return t }
        if t.hasPrefix("\"") && t.hasSuffix("\"") {
            let inner = t.dropFirst().dropLast()
            var result = ""
            result.reserveCapacity(inner.count)
            var escaping = false
            for ch in inner {
                if escaping {
                    switch ch {
                    case "n": result.append("\n")
                    case "r": result.append("\r")
                    case "t": result.append("\t")
                    case "\"": result.append("\"")
                    case "\\": result.append("\\")
                    default:
                        result.append("\\")
                        result.append(ch)
                    }
                    escaping = false
                } else if ch == "\\" {
                    escaping = true
                } else {
                    result.append(ch)
                }
            }
            if escaping { result.append("\\") }
            return result
        }
        if t.hasPrefix("'") && t.hasSuffix("'") {
            return String(t.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return t
    }

    private static let yamlReservedScalars: Set<String> = [
        "null", "~", "true", "false", "yes", "no", "on", "off"
    ]
    private static let yamlLeadingIndicators: Set<Character> = [
        "-", "?", ":", ",", "[", "]", "{", "}", "#", "&", "*", "!", "|", ">", "'", "\"", "%", "@", "`"
    ]

    private func quoteYAMLIfNeeded(_ value: String) -> String {
        let lower = value.lowercased()
        let needsQuotes = value.isEmpty
            || Self.yamlReservedScalars.contains(lower)
            || Int64(value) != nil
            || Double(value) != nil
            || value.first?.isWhitespace == true
            || value.last?.isWhitespace == true
            || (value.first.map { Self.yamlLeadingIndicators.contains($0) } ?? false)
            || value.hasSuffix(":")
            || value.contains(": ")
            || value.contains("#")
            || value.contains("\"")
            || value.contains("'")
            || value.contains("[")
            || value.contains("]")
            || value.contains("{")
            || value.contains("}")
            || value.contains("\n")
            || value.contains("\r")
            || value.contains("\t")
        guard needsQuotes else { return value }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    private func generateUID(prefix: String) -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        let randomPart = (0..<11).map { _ in chars.randomElement()! }
        return prefix + String(randomPart)
    }
}
