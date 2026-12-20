import AppKit
import Foundation
import Observation

public enum MenuBarStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case dualLine = "dual_line"
    case sparklineAndSpeed = "sparkline_speed"
    case singleLine = "single_line"
    case iconOnly = "icon_only"
    case hidden

    var showsSpeed: Bool { self != .iconOnly && self != .hidden }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dualLine: return "双行网速（↑ / ↓）"
        case .sparklineAndSpeed: return "波形 + 双行网速"
        case .singleLine: return "单行紧凑"
        case .iconOnly: return "仅图标（隐藏网速）"
        case .hidden: return "完全隐藏菜单栏项目"
        }
    }
}

public enum SidebarDestination: String, CaseIterable, Identifiable, Hashable, Sendable {
    case overview
    case proxies
    case subscriptions
    case apps
    case connections
    case rules
    case logs
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview: return "概览"
        case .proxies: return "代理节点"
        case .subscriptions: return "订阅管理"
        case .apps: return "应用流量"
        case .connections: return "实时连接"
        case .rules: return "分流规则"
        case .logs: return "内核日志"
        case .settings: return "设置"
        }
    }

    public var symbolName: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .proxies: return "network"
        case .subscriptions: return "tray.full.fill"
        case .apps: return "square.grid.2x2"
        case .connections: return "point.topleft.down.to.point.bottomright.curvepath"
        case .rules: return "list.bullet.rectangle.portrait"
        case .logs: return "waveform.path.ecg.text"
        case .settings: return "slider.horizontal.3"
        }
    }
}

@MainActor
@Observable
public final class AppStore {
    let startup = StartupPreferences()
    // MARK: - Persistent Preferences

    public private(set) var endpoint: CoreEndpoint
    private(set) var backendMode: BackendMode
    var standalone: Bool { backendMode == .standalone }
    private(set) var engineBusy = false
    private(set) var migrationBusy = false
    private var importingProfile = false
    private(set) var otherTunActive = false
    private(set) var helperInstalled = TUNInstaller.installed
    private(set) var operationError: String?
    private(set) var migrationSummary: String?
    private(set) var ownedSystemPort: Int?
    var canMigrate: Bool {
        FileManager.default.fileExists(atPath: ProfileManager.defaultClashVergeDirectory
            .appendingPathComponent("profiles.yaml").path)
    }
    var canChangeBackend: Bool {
        !engineBusy && !migrationBusy && !importingProfile && !isTogglingMaster && !isTogglingTun &&
        !isTogglingSystemProxy && activatingProfileUID == nil && updatingProfileUIDs.isEmpty &&
        !isUpdatingAllProfiles && !isTestingGroup
    }

    public var menuBarStyle: MenuBarStyle {
        didSet {
            if oldValue.showsSpeed {
                UserDefaults.standard.set(oldValue.rawValue, forKey: Keys.lastSpeedStyle)
            }
            UserDefaults.standard.set(menuBarStyle.rawValue, forKey: Keys.menuBarStyle)
            onMenuBarAppearanceChange?()
        }
    }

    var showsMenuBarSpeed: Bool {
        get { menuBarStyle.showsSpeed }
        set {
            guard newValue != showsMenuBarSpeed else { return }
            menuBarStyle = newValue ? lastSpeedStyle : .iconOnly
        }
    }

    private var lastSpeedStyle: MenuBarStyle {
        let saved = UserDefaults.standard.string(forKey: Keys.lastSpeedStyle) ?? ""
        guard let style = MenuBarStyle(rawValue: saved), style.showsSpeed else { return .dualLine }
        return style
    }

    public var showFloatingHUD: Bool {
        didSet {
            UserDefaults.standard.set(showFloatingHUD, forKey: Keys.showFloatingHUD)
            onFloatingHUDChange?(showFloatingHUD)
        }
    }

    public var delayTestURL: String {
        didSet { UserDefaults.standard.set(delayTestURL, forKey: Keys.delayTestURL) }
    }

    public var delayTimeoutMs: Int {
        didSet { UserDefaults.standard.set(delayTimeoutMs, forKey: Keys.delayTimeoutMs) }
    }

    public var showGlobalGroup: Bool {
        didSet {
            UserDefaults.standard.set(showGlobalGroup, forKey: Keys.showGlobalGroup)
            rebuildGroups()
        }
    }

    public var showHiddenGroups: Bool {
        didSet {
            UserDefaults.standard.set(showHiddenGroups, forKey: Keys.showHiddenGroups)
            rebuildGroups()
        }
    }

    private var preferredTunOnConnect: Bool {
        didSet { UserDefaults.standard.set(preferredTunOnConnect, forKey: Keys.preferredTun) }
    }

    private var preferredSystemProxyOnConnect: Bool {
        didSet { UserDefaults.standard.set(preferredSystemProxyOnConnect, forKey: Keys.preferredSysProxy) }
    }

    // MARK: - Live Core, Proxy Takeover & Subscription State

    public var selectedDestination: SidebarDestination = .overview {
        didSet {
            guard oldValue != selectedDestination else { return }
            UserDefaults.standard.set(selectedDestination.rawValue, forKey: "vergeglass.lastPage")
            updateVisibleStreams()
            if selectedDestination == .subscriptions {
                Task { await reloadProfilesList() }
            }
        }
    }

    public var connectionState: CoreConnectionState = .connecting
    public var coreVersion: CoreVersion?
    public var coreConfig: CoreConfig? {
        didSet {
            if oldValue?.proxyMode != coreConfig?.proxyMode { rebuildGroups() }
        }
    }
    public var systemProxyStatus: SystemProxyStatus = .disabled
    public var isTogglingMaster: Bool = false
    public var isTogglingTun: Bool = false
    public var isTogglingSystemProxy: Bool = false

    public var proxies: [String: ProxyItem] = [:] {
        didSet { rebuildGroups() }
    }
    public private(set) var orderedGroups: [ProxyItem] = []
    public var delayOverrides: [String: Int] = [:]
    public var testingProxies: Set<String> = []
    public var isTestingGroup: Bool = false

    public var profiles: [SubscriptionProfile] = []
    public var currentProfileUID: String?
    public var updatingProfileUIDs: Set<String> = []
    public var activatingProfileUID: String?
    public var isUpdatingAllProfiles: Bool = false

    public var trafficHistory: [TrafficSample] = []
    public var currentUpSpeed: Int64 = 0
    public var currentDownSpeed: Int64 = 0
    public var peakDownSpeed: Int64 = 0
    public var peakUpSpeed: Int64 = 0
    public var sessionUpTotal: Int64 = 0
    public var sessionDownTotal: Int64 = 0
    public var memoryInUse: Int64 = 0
    public var trafficActivityLevel: Double = 0.0

    public var liveConnections: [LiveConnectionRow] = []
    public var appTrafficSummaries: [AppTrafficSummary] = []
    public var rules: [RuleItem] = [] {
        didSet {
            var counts: [String: Int] = [:]
            for rule in rules { counts[rule.type, default: 0] += 1 }
            ruleTypes = ["ALL"] + counts.sorted {
                $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key
            }.map(\.key)
        }
    }
    public private(set) var ruleTypes = ["ALL"]

    public var logs: [LogEntry] = []
    public var logLevelFilter: LogLevel = .info {
        didSet { restartLogStream() }
    }
    public var isLogsPaused = false {
        didSet { restartLogStream() }
    }
    static let logLimit = 400

    public var toastMessage: String?

    // Callbacks hooked by AppDelegate / Window Controllers
    public var onMenuBarAppearanceChange: (() -> Void)?
    public var onFloatingHUDChange: ((Bool) -> Void)?
    public var onOpenMainWindow: (() -> Void)?

    // MARK: - Internals

    private var client: any ProxyCoreClient
    private let systemProxyController = SystemProxyController()
    private var profileManager: ProfileManager
    @ObservationIgnored private let runtime = EmbeddedRuntime()
    private var managedTun = false
    @ObservationIgnored private var routeCheckFailures = 0
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var appStarted = false

    private var lifecycleTask: Task<Void, Never>?
    private var trafficTask: Task<Void, Never>?
    private var memoryTask: Task<Void, Never>?
    private var connectionsTask: Task<Void, Never>?
    private var logsTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var profileSchedule: Task<Void, Never>?
    @ObservationIgnored private var lastAutoAttempt: [String: Date] = [:]

    @ObservationIgnored private var sampler = ConnectionSampler()
    @ObservationIgnored private var mainWindowVisible = true
    @ObservationIgnored private var menuPanelVisible = false
    @ObservationIgnored private var pendingLogs: [LogEntry] = []
    @ObservationIgnored private var logFlushTask: Task<Void, Never>?
    @ObservationIgnored private var pollingInterval: Duration?

    private enum Keys {
        static let endpoint = "vergeglass.endpoint"
        static let backend = "vergeglass.backend"
        static let restoreTun = "vergeglass.standalone.restoreTun"
        static let menuBarStyle = "vergeglass.menuBarStyle"
        static let lastSpeedStyle = "vergeglass.lastSpeedStyle"
        static let showFloatingHUD = "vergeglass.showFloatingHUD"
        static let delayTestURL = "vergeglass.delayTestURL"
        static let delayTimeoutMs = "vergeglass.delayTimeoutMs"
        static let showGlobalGroup = "vergeglass.showGlobalGroup"
        static let showHiddenGroups = "vergeglass.showHiddenGroups"
        static let preferredTun = "vergeglass.preferredTun"
        static let preferredSysProxy = "vergeglass.preferredSysProxy"
    }

    public init(
        customClient: (any ProxyCoreClient)? = nil,
        profileManager: ProfileManager? = nil
    ) {
        let savedEndpoint: CoreEndpoint
        if let data = UserDefaults.standard.data(forKey: Keys.endpoint),
           let decoded = try? JSONDecoder().decode(CoreEndpoint.self, from: data) {
            savedEndpoint = decoded
        } else {
            savedEndpoint = .autoDetected
        }

        let selected = BackendMode(rawValue: UserDefaults.standard.string(forKey: Keys.backend) ?? "") ?? .standalone
        let mode: BackendMode = customClient == nil ? selected : .compatible
        self.backendMode = mode
        self.endpoint = savedEndpoint
        self.menuBarStyle = MenuBarStyle(
            rawValue: UserDefaults.standard.string(forKey: Keys.menuBarStyle) ?? ""
        ) ?? .dualLine
        self.showFloatingHUD = UserDefaults.standard.bool(forKey: Keys.showFloatingHUD)
        self.delayTestURL = UserDefaults.standard.string(forKey: Keys.delayTestURL)
            ?? "https://www.gstatic.com/generate_204"
        let savedTimeout = UserDefaults.standard.integer(forKey: Keys.delayTimeoutMs)
        self.delayTimeoutMs = savedTimeout > 0 ? savedTimeout : 5000
        self.showGlobalGroup = UserDefaults.standard.bool(forKey: Keys.showGlobalGroup)
        self.showHiddenGroups = UserDefaults.standard.bool(forKey: Keys.showHiddenGroups)

        let hasSavedPrefs = UserDefaults.standard.object(forKey: Keys.preferredTun) != nil
            || UserDefaults.standard.object(forKey: Keys.preferredSysProxy) != nil
        self.preferredTunOnConnect = hasSavedPrefs ? UserDefaults.standard.bool(forKey: Keys.preferredTun) : true
        self.preferredSystemProxyOnConnect = hasSavedPrefs ? UserDefaults.standard.bool(forKey: Keys.preferredSysProxy) : false

        self.client = customClient ?? MihomoClient(endpoint: mode == .standalone
            ? .unixSocket(path: StandalonePaths.socket) : savedEndpoint)
        self.profileManager = profileManager ?? ProfileManager(baseDirectory: mode == .standalone
            ? StandalonePaths.data : ProfileManager.defaultClashVergeDirectory)
        self.systemProxyStatus = systemProxyController.readStatus()

        let now = Date()
        self.trafficHistory = (0..<60).map { idx in
            TrafficSample(
                timestamp: now.addingTimeInterval(Double(idx - 59)),
                up: 0,
                down: 0
            )
        }
    }

    // MARK: - Computed Views of Core Data

    public var currentMode: ProxyMode {
        coreConfig?.proxyMode ?? .rule
    }

    public var isTunEnabled: Bool {
        if standalone { return managedTun && coreConfig?.tun?.enable == true && connectionState.isConnected }
        return coreConfig?.tun?.enable == true
    }

    public var isSystemProxyEnabled: Bool {
        if standalone {
            return systemProxyStatus.isEnabled && systemProxyStatus.host == "127.0.0.1"
                && ownedSystemPort != nil && systemProxyStatus.port == ownedSystemPort
        }
        return systemProxyStatus.isEnabled
    }

    /// True when the core is alive AND at least one takeover mode (TUN or System Proxy) is active.
    public var isProxyConnected: Bool {
        connectionState.isConnected && (isTunEnabled || isSystemProxyEnabled)
    }

    public var takeoverSummaryText: String {
        guard connectionState.isConnected else { return "内核未连接" }
        switch (isTunEnabled, isSystemProxyEnabled) {
        case (true, true): return "TUN + 系统代理"
        case (true, false): return "TUN 模式 · \(coreConfig?.tun?.device ?? "utun")"
        case (false, true): return "系统代理 · :\(systemProxyStatus.port ?? coreConfig?.activePort ?? 7897)"
        case (false, false): return "已暂停接管"
        }
    }

    public var activeProfile: SubscriptionProfile? {
        guard let uid = currentProfileUID else { return nil }
        return profiles.first(where: { $0.uid == uid })
    }

    private func rebuildGroups() {
        let globalOrder = proxies["GLOBAL"]?.all ?? []
        let orderMap = Dictionary(globalOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })

        let allGroups = proxies.values.filter { item in
            guard item.isGroup else { return false }
            if item.hidden == true && !showHiddenGroups { return false }
            if item.name == "GLOBAL" {
                return currentMode == .global || showGlobalGroup
            }
            return true
        }

        orderedGroups = allGroups.sorted { lhs, rhs in
            if lhs.name == "GLOBAL" { return currentMode == .global }
            if rhs.name == "GLOBAL" { return currentMode != .global }

            let lIdx = orderMap[lhs.name] ?? Int.max
            let rIdx = orderMap[rhs.name] ?? Int.max
            if lIdx != rIdx { return lIdx < rIdx }
            if lhs.canManuallySelect != rhs.canManuallySelect {
                return lhs.canManuallySelect
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    public var primaryGroup: ProxyItem? {
        if currentMode == .global, let global = proxies["GLOBAL"] {
            return global
        }
        return orderedGroups.first(where: { $0.canManuallySelect }) ?? orderedGroups.first
    }

    /// Prefer the active leaf selector in a nested chain. Never offer a group or a
    /// built-in policy as a node, and never change the profile or the routing mode.
    var quickNodeSelection: (group: ProxyItem, nodes: [String])? {
        var current = primaryGroup
        var visited = Set<String>()
        var selection: (group: ProxyItem, nodes: [String])?
        while let group = current, visited.insert(group.name).inserted {
            if group.canManuallySelect {
                var seen = Set<String>()
                let nodes = (group.all ?? []).filter { name in
                    guard let item = proxies[name] else { return false }
                    return !item.isGroup && !item.isBuiltInPolicy && seen.insert(name).inserted
                }
                if !nodes.isEmpty { selection = (group, nodes) }
            }
            current = group.now.flatMap { proxies[$0] }
        }
        return selection
    }

    public var activeExitInfo: (groupName: String, nodeName: String, delay: Int?) {
        if currentMode == .direct {
            return ("直连模式", "DIRECT", nil)
        }
        guard let group = primaryGroup else {
            return ("未检测到策略组", "—", nil)
        }
        let resolved = resolveLeafNodeName(startingFrom: group.now ?? group.name)
        return (group.name, resolved, effectiveDelay(for: resolved))
    }

    public func resolveLeafNodeName(startingFrom name: String, maxDepth: Int = 6) -> String {
        var current = name
        for _ in 0..<maxDepth {
            guard let item = proxies[current], let next = item.now, !next.isEmpty, next != current else {
                break
            }
            current = next
        }
        return current
    }

    public func effectiveDelay(for proxyName: String) -> Int? {
        if let override = delayOverrides[proxyName] {
            return override
        }
        if let latest = proxies[proxyName]?.latestDelay {
            return latest == 0 ? -1 : latest
        }
        return nil
    }

    // MARK: - Lifecycle

    public func start() {
        guard !closing else { return }
        stopAllTasks()
        lifecycleTask = Task { [weak self] in
            guard let self else { return }
            if !self.appStarted {
                self.appStarted = true
                self.startProfileSchedule()
                if self.standalone {
                    self.otherTunActive = await EmbeddedRuntime.otherTun()
                    if CommandLine.arguments.contains("--import-clash-verge"),
                       !FileManager.default.fileExists(atPath: StandalonePaths.data.appendingPathComponent("profiles.yaml").path),
                       self.canMigrate {
                        do { try await self.importLibrary() }
                        catch { self.operationError = "迁移失败 · \(error.localizedDescription)" }
                    }
                    let restore = self.startup.restoreTun && UserDefaults.standard.bool(forKey: Keys.restoreTun)
                    if restore && !self.otherTunActive && !self.helperInstalled &&
                        CommandLine.arguments.contains("--finish-update") &&
                        FileManager.default.fileExists(atPath: HelperPaths.plist) {
                        await self.manageHelper()
                    }
                    self.managedTun = !CommandLine.arguments.contains("--import-clash-verge") &&
                        !self.otherTunActive && self.helperInstalled && restore
                }
            }
            await self.reloadProfilesList()
            guard !Task.isCancelled else { return }
            await self.runConnectionLoop()
        }
    }

    public func stopAllTasks() {
        lifecycleTask?.cancel()
        lifecycleTask = nil
        stopStreams()
    }

    func shutdown() async {
        closing = true
        profileSchedule?.cancel()
        profileSchedule = nil
        stopAllTasks()
        if standalone { await releaseSystemProxy() }
        await runtime.stop()
    }

    private func releaseSystemProxy() async {
        systemProxyStatus = systemProxyController.readStatus()
        if isSystemProxyEnabled && ownedSystemPort != nil {
            _ = await performSystemProxyToggle(false, silent: true)
        }
        ownedSystemPort = nil
    }

    private func configureSession(_ session: EmbeddedRuntime.Session, tun: Bool) {
        managedTun = tun
        routeCheckFailures = 0
        client = session.client
        coreConfig = session.config
    }

    private func launchManaged(tun: Bool, source: Data? = nil, selections: [String: String]? = nil) async throws {
        let config: Data
        if let source { config = source } else { config = try await profileManager.standaloneSource() }
        let choices: [String: String]
        if let selections { choices = selections } else { choices = await profileManager.selections() }
        let session = try await runtime.launch(source: config, library: StandalonePaths.data, tun: tun, selections: choices)
        guard !closing else { await runtime.stop(); throw CancellationError() }
        configureSession(session, tun: tun)
    }

    private func resetSession() {
        coreVersion = nil
        coreConfig = nil
        proxies = [:]
        delayOverrides = [:]
        liveConnections = []
        appTrafficSummaries = []
        rules = []
        logs = []
        currentUpSpeed = 0
        currentDownSpeed = 0
        peakDownSpeed = 0
        peakUpSpeed = 0
        memoryInUse = 0
        sessionUpTotal = 0
        sessionDownTotal = 0
        trafficHistory = (0..<60).map { TrafficSample(timestamp: Date().addingTimeInterval(Double($0 - 59)), up: 0, down: 0) }
        connectionState = .connecting
    }

    func changeBackend(_ mode: BackendMode, external: CoreEndpoint? = nil) async {
        guard canChangeBackend else { return }
        engineBusy = true
        defer { engineBusy = false }
        stopAllTasks()
        if standalone {
            await releaseSystemProxy()
            await runtime.stop()
            UserDefaults.standard.set(false, forKey: Keys.restoreTun)
        }
        managedTun = false
        if let external { endpoint = external; persistEndpoint() }
        backendMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Keys.backend)
        profileManager = ProfileManager(baseDirectory: standalone ? StandalonePaths.data : ProfileManager.defaultClashVergeDirectory)
        client = MihomoClient(endpoint: standalone ? .unixSocket(path: StandalonePaths.socket) : endpoint)
        otherTunActive = standalone ? await EmbeddedRuntime.otherTun() : false
        operationError = nil
        resetSession()
        start()
    }

    public func restartBackend() {
        guard canChangeBackend else { return }
        Task {
            engineBusy = true
            stopAllTasks()
            if standalone { await runtime.stop() }
            connectionState = .connecting
            operationError = nil
            engineBusy = false
            start()
        }
    }

    func manageHelper(remove: Bool = false) async {
        guard standalone, canChangeBackend, !managedTun else { return }
        engineBusy = true
        defer { engineBusy = false; helperInstalled = TUNInstaller.installed }
        do {
            if remove { try await TUNInstaller.uninstall() }
            else {
                try await TUNInstaller.install()
                try await TUNChannel.checkAvailability()
            }
            operationError = nil
            showToast(remove ? "已移除 VergeGlass 后台服务" : "TUN 服务已安装")
        } catch { operationError = error.localizedDescription }
    }

    private func importLibrary() async throws {
        migrationBusy = true
        defer { migrationBusy = false }
        let migrator = VergeMigration()
        let prepared = try await migrator.prepare()
        do {
            try await runtime.validate(prepared.sourceConfig, library: prepared.staging)
            let manager = ProfileManager(baseDirectory: prepared.staging)
            // Read live choices only; the legacy client and all its files remain untouched.
            if FileManager.default.fileExists(atPath: CoreEndpoint.defaultClashVergeSocketPath),
               let uid = await manager.loadProfiles().currentUID,
               let items = try? await MihomoClient(endpoint: .autoDetected).fetchProxies() {
                var choices = await manager.selections()
                for item in items.values where item.canManuallySelect { choices[item.name] = item.now }
                try await manager.saveSelections(choices, for: uid)
            }
            try Task.checkCancellation()
            let backup = try await migrator.commit(prepared)
            migrationSummary = "已迁移 \(prepared.count) 个配置" + (backup != nil ? "，原独立资料库已备份" : "")
            operationError = nil
        } catch {
            try? FileManager.default.removeItem(at: prepared.staging)
            throw error
        }
    }

    func migrateFromClashVerge() async {
        guard standalone, canChangeBackend, !managedTun else { return }
        do {
            try await importLibrary()
            await reloadProfilesList()
            restartBackend()
            showToast(migrationSummary ?? "已迁移")
        } catch {
            operationError = error.localizedDescription
            showToast("迁移失败，原资料已保留")
        }
    }

    // Called only from the explicit handover confirmation in the foreground.
    func handOverTun() async {
        guard standalone, canChangeBackend, currentProfileUID != nil else { return }
        if !TUNInstaller.installed {
            await manageHelper()
            guard helperInstalled else { return }
        }
        do { try await TUNChannel.checkAvailability() }
        catch { operationError = error.localizedDescription; return }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.clash-verge-rev.clash-verge-rev")
        let reopen = apps.first?.bundleURL
        engineBusy = true
        for app in apps { _ = app.terminate() }
        for _ in 0..<40 {
            if !(await EmbeddedRuntime.otherTun()) { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        await inspectNetwork()
        engineBusy = false
        guard !otherTunActive else {
            operationError = "原客户端仍在使用 TUN，请从 Clash Verge 菜单退出后重试。"
            return
        }
        let success = await performTunToggle(true, silent: false)
        if !success, let reopen, apps.allSatisfy(\.isTerminated) {
            NSWorkspace.shared.open(reopen)
        }
    }

    func inspectNetwork() async {
        guard standalone else { return }
        otherTunActive = await EmbeddedRuntime.otherTun()
        helperInstalled = TUNInstaller.installed
    }

    func wakeFromSleep() {
        guard standalone, canChangeBackend, !closing else { return }
        Task {
            await inspectNetwork()
            guard standalone, canChangeBackend, !closing else { return }
            if managedTun, let config = coreConfig, !(await runtime.checkRoutes(config)) {
                restartBackend()
            } else if !connectionState.isConnected {
                restartBackend()
            }
        }
    }

    private func saveRuntimePreferences() async {
        guard standalone, let config = coreConfig else { return }
        do {
            let data = try await profileManager.standaloneSource()
            var object = try RuntimeConfig.object(data)
            object["mode"] = config.mode
            object["allow-lan"] = config.allowLan
            object["ipv6"] = config.ipv6
            try await profileManager.saveStandalone(RuntimeConfig.json(object))
        } catch { operationError = error.localizedDescription }
    }

    public func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    private func stopStreams() {
        trafficTask?.cancel()
        memoryTask?.cancel()
        connectionsTask?.cancel()
        stopLogStream()
        pollingInterval = nil
        trafficTask = nil
        memoryTask = nil
        connectionsTask = nil
    }

    private func runConnectionLoop() async {
        while !Task.isCancelled {
            do {
                if standalone, !(await runtime.running(tun: managedTun)) {
                    do { try await launchManaged(tun: managedTun) }
                    catch {
                        if Task.isCancelled { return }
                        guard managedTun else { throw error }
                        managedTun = false
                        operationError = "TUN 未恢复 · \(error.localizedDescription)"
                        try await launchManaged(tun: false)
                    }
                }
                let version = try await client.fetchVersion()
                async let cfg = client.fetchConfig()
                async let prx = client.fetchProxies()
                async let rls = client.fetchRules()
                let (config, groups, rules) = try await (cfg, prx, try? rls)
                try Task.checkCancellation()
                coreVersion = version
                coreConfig = config
                proxies = groups
                self.rules = rules ?? []
                systemProxyStatus = systemProxyController.readStatus()
                connectionState = .connected(version: version.version)
                startStreams()

                while !Task.isCancelled && connectionState.isConnected {
                    try await Task.sleep(for: .seconds(5), tolerance: .milliseconds(250))
                    guard connectionState.isConnected else { break }
                    let freshConfig = try await client.fetchConfig()
                    try Task.checkCancellation()
                    if standalone {
                        if managedTun && !EmbeddedRuntime.workingTunnel(freshConfig) {
                            throw RuntimeFailure("TUN 设备已失效，正在重启内核。")
                        }
                        if managedTun {
                            let ok = await runtime.checkRoutes(freshConfig)
                            routeCheckFailures = ok ? 0 : routeCheckFailures + 1
                            if routeCheckFailures >= 2 {
                                throw RuntimeFailure("路由已失效，正在恢复内置 TUN。")
                            }
                        }
                        let conflict = await EmbeddedRuntime.otherTun()
                        try Task.checkCancellation()
                        otherTunActive = conflict
                        if conflict && managedTun {
                            managedTun = false
                            operationError = "检测到 Clash Verge 接管，已撤回内置 TUN。"
                            throw RuntimeFailure("已避免双重接管。")
                        }
                    }
                    if coreConfig != freshConfig { coreConfig = freshConfig }
                    let status = systemProxyController.readStatus()
                    if systemProxyStatus != status { systemProxyStatus = status }
                    if mainWindowVisible || menuPanelVisible || showFloatingHUD {
                        let freshProxies = try await client.fetchProxies()
                        try Task.checkCancellation()
                        if proxies != freshProxies { proxies = freshProxies }
                    }
                }
                stopStreams()
            } catch {
                if Task.isCancelled { return }
                stopStreams()
                if standalone { await runtime.stop() }
                if Task.isCancelled { return }
                self.currentUpSpeed = 0
                self.currentDownSpeed = 0
                self.connectionState = .disconnected(reason: error.localizedDescription)
                try? await Task.sleep(for: .seconds(2.5))
            }
        }
    }

    private func startStreams() {
        stopStreams()

        sampler = ConnectionSampler()
        trafficTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await sample in client.trafficStream() {
                    if Task.isCancelled { break }
                    self.ingestTraffic(sample)
                }
                if !Task.isCancelled {
                    self.connectionState = .disconnected(reason: "流量流已断开，正在重连…")
                }
            } catch {
                if !Task.isCancelled {
                    self.connectionState = .disconnected(reason: error.localizedDescription)
                }
            }
        }

        updateVisibleStreams()
    }

    func setMainWindowVisible(_ visible: Bool) {
        guard mainWindowVisible != visible else { return }
        mainWindowVisible = visible
        updateVisibleStreams()
    }

    func setMenuPanelVisible(_ visible: Bool) {
        guard menuPanelVisible != visible else { return }
        menuPanelVisible = visible
        updateConnectionPolling()
    }

    private func updateVisibleStreams() {
        updateConnectionPolling()
        restartLogStream()
        let needsMemory = mainWindowVisible && selectedDestination == .overview && connectionState.isConnected
        guard needsMemory else {
            memoryTask?.cancel()
            memoryTask = nil
            return
        }
        guard memoryTask == nil else { return }
        let activeClient = client
        memoryTask = Task { [weak self] in
            do {
                for try await mem in activeClient.memoryStream() {
                    guard !Task.isCancelled else { return }
                    if mem.inuse > 0 { self?.memoryInUse = mem.inuse }
                }
            } catch {}
        }
    }

    private func updateConnectionPolling() {
        let interval: Duration?
        if !connectionState.isConnected || (!mainWindowVisible && !menuPanelVisible) {
            interval = nil
        } else if mainWindowVisible && (selectedDestination == .apps || selectedDestination == .connections) {
            interval = .milliseconds(1500)
        } else if menuPanelVisible || selectedDestination == .overview {
            interval = .seconds(3)
        } else {
            interval = .seconds(8)
        }
        guard pollingInterval != interval else { return }
        pollingInterval = interval
        connectionsTask?.cancel()
        connectionsTask = nil
        guard let interval else { return }
        connectionsTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshConnections()
                try? await Task.sleep(for: interval, tolerance: .milliseconds(100))
            }
        }
    }

    private func stopLogStream() {
        logsTask?.cancel()
        logsTask = nil
        logFlushTask?.cancel()
        logFlushTask = nil
        pendingLogs.removeAll(keepingCapacity: true)
    }

    private func restartLogStream() {
        stopLogStream()
        guard connectionState.isConnected, mainWindowVisible, selectedDestination == .logs, !isLogsPaused else { return }
        let level = logLevelFilter
        let activeClient = client
        logsTask = Task { [weak self] in
            do {
                for try await raw in activeClient.logStream(level: level) {
                    guard let self, !Task.isCancelled else { return }
                    self.enqueueLog(raw)
                }
            } catch {}
        }
    }

    // Schedule the flush on the first entry so a quiet stream never strands its last lines.
    private func enqueueLog(_ raw: RawLogPayload) {
        if pendingLogs.count >= Self.logLimit * 2 { pendingLogs.removeFirst(Self.logLimit) }
        pendingLogs.append(LogEntry(level: raw.type, payload: raw.payload))
        guard logFlushTask == nil else { return }
        logFlushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            self.logFlushTask = nil
            self.logs = Array((self.logs + self.pendingLogs).suffix(Self.logLimit))
            self.pendingLogs.removeAll(keepingCapacity: true)
        }
    }

    // MARK: - Data Ingestion

    private func ingestTraffic(_ payload: TrafficPayload) {
        currentUpSpeed = payload.up
        currentDownSpeed = payload.down
        peakUpSpeed = max(peakUpSpeed, payload.up)
        peakDownSpeed = max(peakDownSpeed, payload.down)
        if let upTotal = payload.upTotal { sessionUpTotal = upTotal }
        if let downTotal = payload.downTotal { sessionDownTotal = downTotal }

        let sample = TrafficSample(
            timestamp: Date(),
            up: payload.up,
            down: payload.down,
            upTotal: payload.upTotal,
            downTotal: payload.downTotal
        )
        trafficHistory.append(sample)
        if trafficHistory.count > 60 {
            trafficHistory.removeFirst(trafficHistory.count - 60)
        }

        let combinedBytes = Double(max(payload.down + payload.up, 0))
        let rawActivity = combinedBytes < 512 ? 0.0 : min(max(log10(combinedBytes / 512.0) / 4.3, 0.0), 1.0)
        trafficActivityLevel = trafficActivityLevel * 0.65 + rawActivity * 0.35
    }

    private func refreshConnections() async {
        let activeSampler = sampler
        guard let snapshot = try? await client.fetchConnections(),
              !Task.isCancelled, activeSampler === sampler else { return }
        let report = await activeSampler.sample(snapshot.connections ?? [])
        guard !Task.isCancelled, activeSampler === sampler else { return }
        sessionUpTotal = max(sessionUpTotal, snapshot.uploadTotal)
        sessionDownTotal = max(sessionDownTotal, snapshot.downloadTotal)
        if let mem = snapshot.memory, mem > 0 { memoryInUse = mem }
        liveConnections = report.connections
        appTrafficSummaries = report.apps
    }

    // MARK: - Connection Master Switch, TUN & System Proxy Actions

    public func setMasterProxyEnabled(_ enabled: Bool) async {
        guard !isTogglingMaster, !engineBusy, !migrationBusy else { return }
        isTogglingMaster = true
        defer { isTogglingMaster = false }

        if enabled {
            let wantTun = standalone || preferredTunOnConnect || !preferredSystemProxyOnConnect
            let wantSys = !standalone && preferredSystemProxyOnConnect
            var activated: [String] = []

            if wantTun {
                let ok = await performTunToggle(true, silent: true)
                if ok { activated.append("TUN") }
            }
            if wantSys {
                let ok = await performSystemProxyToggle(true, silent: true)
                if ok { activated.append("系统代理") }
            }
            if !activated.isEmpty {
                showToast("已开启代理接管（\(activated.joined(separator: " + "))）")
            }
        } else {
            // Remember user's active takeover choices before turning off
            if isTunEnabled || isSystemProxyEnabled {
                preferredTunOnConnect = isTunEnabled
                preferredSystemProxyOnConnect = isSystemProxyEnabled
            }
            if isTunEnabled {
                _ = await performTunToggle(false, silent: true)
            }
            if isSystemProxyEnabled {
                _ = await performSystemProxyToggle(false, silent: true)
            }
            if !isTunEnabled && !isSystemProxyEnabled { showToast("已暂停代理接管") }
        }
    }

    public func setTunEnabled(_ enabled: Bool) async {
        _ = await performTunToggle(enabled, silent: false)
    }

    @discardableResult
    private func performTunToggle(_ enabled: Bool, silent: Bool) async -> Bool {
        guard !isTogglingTun, !engineBusy, !migrationBusy, activatingProfileUID == nil else { return false }
        isTogglingTun = true
        defer { isTogglingTun = false }

        if standalone {
            do {
                if enabled {
                    await inspectNetwork()
                    guard !otherTunActive else {
                        throw RuntimeFailure("Clash Verge 正在使用 TUN。请先退出原客户端，再开启内置 TUN。")
                    }
                    guard currentProfileUID != nil else { throw RuntimeFailure("请先迁移或启用一份订阅配置。") }
                    if !helperInstalled {
                        try await TUNInstaller.install()
                        helperInstalled = TUNInstaller.installed
                    }
                    try await TUNChannel.checkAvailability()
                }
                stopAllTasks()
                connectionState = .connecting
                do {
                    try await launchManaged(tun: enabled)
                } catch {
                    managedTun = false
                    UserDefaults.standard.set(false, forKey: Keys.restoreTun)
                    await runtime.stop()
                    start()
                    throw error
                }
                UserDefaults.standard.set(enabled, forKey: Keys.restoreTun)
                operationError = nil
                start()
                if !silent { showToast(enabled ? "内置 TUN 已接管" : "已关闭内置 TUN") }
                return true
            } catch {
                operationError = error.localizedDescription
                showToast(error.localizedDescription)
                return false
            }
        }

        do {
            let patch: ConfigPatch
            if enabled {
                let stack = coreConfig?.tun?.stack?.lowercased() ?? "mips"
                patch = ConfigPatch(
                    tun: TunPatch(
                        enable: true,
                        stack: stack.isEmpty ? "mips" : stack,
                        autoRoute: true,
                        autoDetectInterface: true,
                        dnsHijack: ["any:53"]
                    )
                )
            } else {
                patch = ConfigPatch(tun: TunPatch(enable: false))
            }

            try await client.patchConfig(patch)
            coreConfig = try await client.fetchConfig()
            if enabled {
                preferredTunOnConnect = true
            }
            if !silent {
                let dev = coreConfig?.tun?.device ?? "utun"
                showToast(enabled ? "已开启 TUN 模式（\(dev)）" : "已关闭 TUN 模式")
            }
            return true
        } catch {
            showToast("切换 TUN 模式失败：\(error.localizedDescription)")
            return false
        }
    }

    public func setSystemProxyEnabled(_ enabled: Bool) async {
        _ = await performSystemProxyToggle(enabled, silent: false)
    }

    @discardableResult
    private func performSystemProxyToggle(_ enabled: Bool, silent: Bool) async -> Bool {
        guard !isTogglingSystemProxy else { return false }
        isTogglingSystemProxy = true
        defer { isTogglingSystemProxy = false }

        let port = coreConfig?.activePort ?? 7897
        if standalone {
            systemProxyStatus = systemProxyController.readStatus()
            if (systemProxyStatus.isEnabled && !isSystemProxyEnabled) || (enabled && otherTunActive) {
                showToast("其他程序正在接管网络，未修改系统代理")
                return false
            }
            if !enabled && ownedSystemPort == nil { return true }
        }
        do {
            systemProxyStatus = try await systemProxyController.setEnabled(enabled, host: "127.0.0.1", port: port)
            if standalone { ownedSystemPort = enabled ? port : nil }
            if enabled && !standalone {
                preferredSystemProxyOnConnect = true
            }
            if !silent {
                showToast(enabled ? "已开启系统代理（127.0.0.1:\(port)）" : "已关闭系统代理")
            }
            return true
        } catch {
            systemProxyStatus = systemProxyController.readStatus()
            showToast(error.localizedDescription)
            return false
        }
    }

    // MARK: - Subscription Management Actions

    private func startProfileSchedule() {
        guard profileSchedule == nil else { return }
        profileSchedule = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60), tolerance: .seconds(10)) }
                catch { return }
                await self?.updateDueSubscriptions()
            }
        }
    }

    private func updateDueSubscriptions() async {
        guard standalone, startup.autoUpdates, canChangeBackend, connectionState.isConnected else { return }
        let now = Date()
        for profile in profiles where profile.type == .remote && profile.allowAutoUpdate {
            guard !closing, standalone, startup.autoUpdates, canChangeBackend, !Task.isCancelled else { return }
            let interval = TimeInterval(max(15, profile.updateIntervalMinutes)) * 60
            guard now.timeIntervalSince(profile.updatedAt ?? .distantPast) >= interval,
                  now.timeIntervalSince(lastAutoAttempt[profile.uid] ?? .distantPast) >= min(1800, interval)
            else { continue }
            lastAutoAttempt[profile.uid] = now
            await updateProfile(uid: profile.uid)
        }
    }


    public func reloadProfilesList() async {
        let snapshot = await profileManager.loadProfiles()
        self.currentProfileUID = snapshot.currentUID
        self.profiles = snapshot.profiles
    }

    public func importRemoteProfile(
        name: String?,
        url: String,
        updateIntervalMinutes: Int,
        useProxy: Bool,
        activateImmediately: Bool
    ) async throws -> SubscriptionProfile {
        let localPort = coreConfig?.activePort ?? 7897
        guard !migrationBusy && !engineBusy && !importingProfile else { throw RuntimeFailure("正在切换资料库，请稍后重试。") }
        importingProfile = true
        defer { importingProfile = false }
        let created = try await profileManager.importRemoteProfile(
            name: name,
            urlString: url,
            updateIntervalMinutes: updateIntervalMinutes,
            useProxy: useProxy,
            localProxyPort: localPort
        )
        await reloadProfilesList()

        if activateImmediately {
            await activateProfile(uid: created.uid)
        } else {
            showToast("已导入订阅「\(created.name)」")
        }
        return created
    }

    public func updateProfile(uid: String) async {
        guard !migrationBusy, !engineBusy, !isUpdatingAllProfiles, !updatingProfileUIDs.contains(uid) else { return }
        updatingProfileUIDs.insert(uid)
        defer { updatingProfileUIDs.remove(uid) }

        let localPort = coreConfig?.activePort ?? 7897
        do {
            let updated = try await profileManager.updateRemoteProfile(
                uid: uid,
                localProxyPort: localPort
            )
            guard !closing && !Task.isCancelled else { return }
            await reloadProfilesList()

            if uid == currentProfileUID {
                await activateProfile(uid: uid, toastOverride: "已更新并热重载「\(updated.name)」")
            } else {
                showToast("已更新订阅「\(updated.name)」")
            }
        } catch {
            showToast("更新失败：\(error.localizedDescription)")
        }
    }

    public func updateAllRemoteProfiles() async {
        guard !migrationBusy, !engineBusy, !isUpdatingAllProfiles, updatingProfileUIDs.isEmpty else { return }
        let remoteProfiles = profiles.filter { $0.type == .remote }
        guard !remoteProfiles.isEmpty else {
            showToast("没有可在线更新的远程订阅")
            return
        }

        isUpdatingAllProfiles = true
        defer { isUpdatingAllProfiles = false }

        let localPort = coreConfig?.activePort ?? 7897
        var succeeded = 0
        var failed = 0
        var activeWasUpdated = false

        for profile in remoteProfiles {
            guard !closing, !Task.isCancelled else { return }
            updatingProfileUIDs.insert(profile.uid)
            do {
                _ = try await profileManager.updateRemoteProfile(
                    uid: profile.uid,
                    localProxyPort: localPort
                )
                succeeded += 1
                if profile.uid == currentProfileUID {
                    activeWasUpdated = true
                }
            } catch {
                failed += 1
            }
            updatingProfileUIDs.remove(profile.uid)
        }

        await reloadProfilesList()
        if activeWasUpdated, let uid = currentProfileUID {
            await activateProfile(uid: uid, toastOverride: "全部更新完成：成功 \(succeeded)\(failed > 0 ? "，失败 \(failed)" : "")，已热重载当前配置")
        } else {
            showToast("更新完成：成功 \(succeeded) 个\(failed > 0 ? "，失败 \(failed) 个" : "")")
        }
    }

    public func activateProfile(uid: String, toastOverride: String? = nil) async {
        guard activatingProfileUID == nil, !isTogglingTun, !engineBusy, !migrationBusy else { return }
        activatingProfileUID = uid
        defer { activatingProfileUID = nil }

        if standalone {
            do {
                let previous = try await profileManager.standaloneSource()
                let proposed = try await profileManager.standaloneProfile(uid: uid, current: previous)
                try await runtime.validate(proposed, library: StandalonePaths.data)
                let tunnel = managedTun
                let choices = await profileManager.selections(for: uid)
                stopAllTasks()
                connectionState = .connecting
                do {
                    try await launchManaged(tun: tunnel, source: proposed, selections: choices)
                    try await profileManager.saveStandalone(proposed, uid: uid)
                } catch {
                    await runtime.stop()
                    managedTun = tunnel
                    start()
                    throw error
                }
                delayOverrides.removeAll()
                operationError = nil
                await reloadProfilesList()
                start()
                showToast(toastOverride ?? "已切换至 \(activeProfile?.name ?? uid)")
            } catch {
                operationError = error.localizedDescription
                showToast("切换失败，已保留上次可用配置")
            }
            return
        }

        let socketPath: String
        switch endpoint {
        case .unixSocket(let p): socketPath = p
        case .http: socketPath = CoreEndpoint.defaultClashVergeSocketPath
        }

        do {
            let mergedYAML = try await profileManager.buildMergedRuntimeYAML(
                for: uid,
                liveConfig: coreConfig,
                socketPath: socketPath
            )
            try await client.reloadConfig(payload: mergedYAML, force: true)
            try await profileManager.persistActivatedProfile(uid: uid, mergedYAML: mergedYAML)

            currentProfileUID = uid
            delayOverrides.removeAll()
            await refreshAll()
            await reloadProfilesList()

            let name = profiles.first(where: { $0.uid == uid })?.name ?? uid
            showToast(toastOverride ?? "已切换并热重载配置「\(name)」")
        } catch {
            showToast("切换配置失败：\(error.localizedDescription)")
        }
    }

    public func editProfile(
        uid: String,
        name: String,
        url: String?,
        updateIntervalMinutes: Int,
        allowAutoUpdate: Bool,
        useProxyForUpdate: Bool
    ) async throws {
        guard !migrationBusy && !engineBusy else { throw RuntimeFailure("正在切换资料库，请稍后重试。") }
        let updated = try await profileManager.editProfile(
            uid: uid,
            name: name,
            url: url,
            updateIntervalMinutes: updateIntervalMinutes,
            allowAutoUpdate: allowAutoUpdate,
            useProxyForUpdate: useProxyForUpdate
        )
        await reloadProfilesList()
        showToast("已保存「\(updated.name)」设置")
    }

    public func deleteProfile(uid: String) async {
        guard !migrationBusy, !engineBusy, !isUpdatingAllProfiles, !updatingProfileUIDs.contains(uid) else { return }
        if standalone && uid == currentProfileUID {
            showToast("请先启用其他配置，再删除当前配置")
            return
        }
        do {
            let name = profiles.first(where: { $0.uid == uid })?.name ?? uid
            try await profileManager.deleteProfile(uid: uid)
            await reloadProfilesList()
            showToast("已删除订阅「\(name)」")
        } catch {
            showToast("删除失败：\(error.localizedDescription)")
        }
    }

    public func revealProfileInFinder(_ profile: SubscriptionProfile) {
        Task {
            let url = await profileManager.fileURL(for: profile)
            await MainActor.run {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    // MARK: - Core & Proxy Actions

    public func refreshAll() async {
        systemProxyStatus = systemProxyController.readStatus()
        do {
            async let cfg = client.fetchConfig()
            async let prx = client.fetchProxies()
            async let rls = client.fetchRules()
            async let conns: Void = refreshConnections()
            coreConfig = try await cfg
            proxies = try await prx
            rules = (try? await rls) ?? rules
            await conns
        } catch {
            showToast("刷新失败：\(error.localizedDescription)")
        }
    }

    public func setMode(_ mode: ProxyMode) async {
        do {
            try await client.patchConfig(ConfigPatch(mode: mode.rawValue))
            coreConfig = try await client.fetchConfig()
            await saveRuntimePreferences()
            showToast("已切换至\(mode.localizedTitle)模式")
        } catch {
            showToast("切换模式失败：\(error.localizedDescription)")
        }
    }

    public func toggleAllowLan(_ enabled: Bool) async {
        do {
            try await client.patchConfig(ConfigPatch(allowLan: enabled))
            coreConfig = try await client.fetchConfig()
            await saveRuntimePreferences()
            showToast(enabled ? "已开启局域网共享" : "已关闭局域网共享")
        } catch {
            showToast("更新设置失败：\(error.localizedDescription)")
        }
    }

    public func toggleIPv6(_ enabled: Bool) async {
        do {
            try await client.patchConfig(ConfigPatch(ipv6: enabled))
            coreConfig = try await client.fetchConfig()
            await saveRuntimePreferences()
        } catch {
            showToast("更新 IPv6 失败：\(error.localizedDescription)")
        }
    }

    public func selectProxy(group: String, proxy: String) async {
        do {
            try await client.selectProxy(group: group, proxy: proxy)
            proxies = try await client.fetchProxies()
            if standalone, let uid = currentProfileUID {
                var choices = await profileManager.selections(for: uid)
                choices[group] = proxy
                try await profileManager.saveSelections(choices, for: uid)
            }
            showToast("\(group) → \(proxy)")
        } catch {
            showToast("切换节点失败：\(error.localizedDescription)")
        }
    }

    public func testDelay(for proxyName: String) async {
        guard !testingProxies.contains(proxyName) else { return }
        testingProxies.insert(proxyName)
        defer { testingProxies.remove(proxyName) }

        do {
            let delay = try await client.measureDelay(
                proxy: proxyName,
                testURL: delayTestURL,
                timeoutMs: delayTimeoutMs
            )
            delayOverrides[proxyName] = delay > 0 ? delay : -1
        } catch {
            delayOverrides[proxyName] = -1
        }
    }

    func testQuickNodeDelays() async {
        guard connectionState.isConnected, let selection = quickNodeSelection else { return }
        await measureDelays(selection.nodes, groupName: selection.group.name)
    }

    public func testGroupDelays(group: ProxyItem) async {
        let candidates = (group.all ?? []).filter { name in
            guard let item = proxies[name] else { return true }
            return !item.isBuiltInPolicy
        }
        await measureDelays(candidates, groupName: group.name)
    }

    private func measureDelays(_ names: [String], groupName: String) async {
        guard !isTestingGroup else { return }
        var seen: Set<String> = []
        let candidates = names.filter { !testingProxies.contains($0) && seen.insert($0).inserted }
        guard !candidates.isEmpty else { return }

        isTestingGroup = true
        defer { isTestingGroup = false }

        let url = delayTestURL
        let timeout = delayTimeoutMs
        let activeClient = client

        testingProxies.formUnion(candidates)

        await withTaskGroup(of: (String, Int).self) { taskGroup in
            var iterator = candidates.makeIterator()
            let maxConcurrent = 6

            let measure: @Sendable (String) async -> (String, Int) = { name in
                do {
                    let ms = try await activeClient.measureDelay(proxy: name, testURL: url, timeoutMs: timeout)
                    return (name, ms > 0 ? ms : -1)
                } catch {
                    return (name, -1)
                }
            }
            for _ in 0..<maxConcurrent {
                guard let next = iterator.next() else { break }
                taskGroup.addTask { await measure(next) }
            }
            for await (name, ms) in taskGroup {
                delayOverrides[name] = ms
                testingProxies.remove(name)
                if let next = iterator.next() {
                    taskGroup.addTask { await measure(next) }
                }
            }
        }

        showToast("已完成 \(groupName) 测速（\(candidates.count) 个节点）")
    }

    public func autoSelectFastest(in group: ProxyItem) async {
        guard group.canManuallySelect else { return }
        await testGroupDelays(group: group)
        let candidates = (group.all ?? []).compactMap { name -> (String, Int)? in
            guard let item = proxies[name], !item.isBuiltInPolicy else { return nil }
            guard let ms = effectiveDelay(for: name), ms > 0 else { return nil }
            return (name, ms)
        }
        if let best = candidates.min(by: { $0.1 < $1.1 }) {
            await selectProxy(group: group.name, proxy: best.0)
            showToast("已优选最快节点：\(best.0)（\(best.1) ms）")
        } else {
            showToast("没有可用的测速结果")
        }
    }

    public func closeConnection(id: String) async {
        do {
            try await client.closeConnection(id: id)
            liveConnections.removeAll { $0.id == id }
        } catch {
            showToast("断开连接失败：\(error.localizedDescription)")
        }
    }

    public func closeConnections(for app: AppTrafficSummary) async {
        for row in app.connections {
            try? await client.closeConnection(id: row.id)
        }
        await refreshConnections()
        showToast("已断开 \(app.processName) 的 \(app.connectionCount) 个连接")
    }

    public func closeAllConnections() async {
        do {
            try await client.closeAllConnections()
            liveConnections.removeAll()
            appTrafficSummaries.removeAll()
            showToast("已断开所有活跃连接")
        } catch {
            showToast("断开全部连接失败：\(error.localizedDescription)")
        }
    }

    public func flushFakeIP() async {
        do {
            try await client.flushFakeIP()
            showToast("已清理 FakeIP 缓存")
        } catch {
            showToast("清理 FakeIP 失败：\(error.localizedDescription)")
        }
    }

    public func clearLogs() {
        pendingLogs.removeAll(keepingCapacity: true)
        logs.removeAll()
    }

    private func persistEndpoint() {
        if let data = try? JSONEncoder().encode(endpoint) {
            UserDefaults.standard.set(data, forKey: Keys.endpoint)
        }
    }
}
