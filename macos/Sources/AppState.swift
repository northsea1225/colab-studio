import AppKit
import Combine
import Foundation
import UserNotifications

@MainActor
final class AppState: ObservableObject {
    @Published var snapshot: StatusSnapshot?
    @Published var accountPool: AccountPoolSnapshot?
    @Published var isLoading: Bool = false
    @Published var isLogsLoading: Bool = false
    @Published var isAccountsLoading: Bool = false
    @Published var isActionInFlight: Bool = false
    @Published var isAccountActionInFlight: Bool = false
    @Published var isConfigSaving: Bool = false
    @Published var isModelActionInFlight: Bool = false
    @Published var isSyncingMagpie: Bool = false
    @Published var actionLabel: String?
    @Published var modelActionLabel: String?
    @Published var pullProgress: Double? = nil
    @Published var pullDetailText: String? = nil
    @Published var lastUpdated: Date?
    @Published var toastMessage: String?
    @Published var toastIsError: Bool = false

    @Published var probeResult: ProbeResult?
    @Published var isProbing: Bool = false
    @Published var chatTestResult: ChatTestResult?
    @Published var isTestingChat: Bool = false

    @Published var onlineOllamaResults: [OnlineModelItem] = []
    @Published var onlineHfResults: [OnlineModelItem] = []
    @Published var isSearchingOnline: Bool = false
    @Published var onlineSearchError: String?
    @Published var onlineTagsCache: [String: [OnlineModelTag]] = [:]
    @Published var loadingTagsKeys: Set<String> = []
    @Published var tagsErrorByKey: [String: String] = [:]

    // Persistent Studio view browsing state across tab switches
    @Published var studioCatalogSource: CatalogSourceMode = .curated
    @Published var studioSelectedCategory: String = "全部"
    @Published var studioOnlyFitGpu: Bool = false
    @Published var studioSearchText: String = ""
    @Published var studioOnlineQuery: String = ""
    @Published var studioExpandedOnlineIds: Set<String> = []

    @Published var selectedTab: AppTab = .dashboard

    @Published var autoRefreshInterval: Int {
        didSet {
            UserDefaults.standard.set(autoRefreshInterval, forKey: "qwen.autoRefreshInterval")
            reschedulePolling()
        }
    }
    @Published var menuBarStyle: MenuBarStyle {
        didSet { UserDefaults.standard.set(menuBarStyle.rawValue, forKey: "qwen.menuBarStyle") }
    }
    @Published var notificationsEnabled: Bool {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "qwen.notificationsEnabled") }
    }
    @Published var autoSyncMagpie: Bool {
        didSet { UserDefaults.standard.set(autoSyncMagpie, forKey: "qwen.autoSyncMagpie") }
    }
    @Published var pinnedModelIds: Set<String> {
        didSet { UserDefaults.standard.set(Array(pinnedModelIds).sorted(), forKey: "qwen.pinnedModels") }
    }

    let helperPath: String
    let repoDir: String
    let baseURL: String
    let vpsLabel: String

    var openaiEndpoint: String {
        baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/v1"
    }

    var endpointHost: String {
        URL(string: baseURL)?.host ?? "llm.example.com"
    }

    private var pollTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var refreshInFlight = false
    private var pendingForceFast: Bool? = nil
    private var stateGeneration: Int = 0
    private var fastCycleCount = 0
    private var userTriggeredStop = false
    private var activeModelProcess: Process? = nil
    private var modelActionCancelled = false

    init() {
        let bundledHelper = (Bundle.main.object(forInfoDictionaryKey: "ColabHelperPath") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "QwenHelperPath") as? String)
        self.helperPath = bundledHelper ?? (FileManager.default.currentDirectoryPath + "/scripts/colab-app-helper.sh")
        self.repoDir = URL(fileURLWithPath: self.helperPath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .path
        let bundledBase = (Bundle.main.object(forInfoDictionaryKey: "ColabBaseURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = (bundledBase?.isEmpty == false) ? bundledBase! : "https://llm.example.com"
        let bundledLabel = (Bundle.main.object(forInfoDictionaryKey: "ColabVpsLabel") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.vpsLabel = (bundledLabel?.isEmpty == false) ? bundledLabel! : "vps-controller"

        let defaults = UserDefaults.standard
        if defaults.object(forKey: "qwen.autoRefreshInterval") != nil {
            self.autoRefreshInterval = defaults.integer(forKey: "qwen.autoRefreshInterval")
        } else {
            self.autoRefreshInterval = 30
        }
        if let rawStyle = defaults.string(forKey: "qwen.menuBarStyle"),
           let parsed = MenuBarStyle(rawValue: rawStyle) {
            self.menuBarStyle = parsed
        } else {
            self.menuBarStyle = .compact
        }
        if defaults.object(forKey: "qwen.notificationsEnabled") != nil {
            self.notificationsEnabled = defaults.bool(forKey: "qwen.notificationsEnabled")
        } else {
            self.notificationsEnabled = true
        }
        if defaults.object(forKey: "qwen.autoSyncMagpie") != nil {
            self.autoSyncMagpie = defaults.bool(forKey: "qwen.autoSyncMagpie")
        } else {
            self.autoSyncMagpie = true
        }
        if let savedPins = defaults.stringArray(forKey: "qwen.pinnedModels") {
            self.pinnedModelIds = Set(savedPins)
        } else {
            self.pinnedModelIds = ["huihui_ai/Qwen3.8-abliterated:latest"]
        }
    }

    func isPinned(_ modelId: String) -> Bool {
        pinnedModelIds.contains { QwenFormatters.modelsEqual($0, modelId) }
    }

    func togglePin(_ modelId: String) {
        let matching = pinnedModelIds.filter { QwenFormatters.modelsEqual($0, modelId) }
        if !matching.isEmpty {
            pinnedModelIds.subtract(matching)
            showToast("已取消收藏 \(QwenFormatters.shortModelName(modelId))")
        } else {
            pinnedModelIds.insert(modelId)
            showToast("已收藏常用模型 \(QwenFormatters.shortModelName(modelId))")
        }
    }

    var currentState: InstanceState {
        snapshot?.state ?? .loading
    }

    var runtimeConfig: RuntimeConfig {
        snapshot?.config ?? RuntimeConfig(
            gpuType: "A100",
            highMem: false,
            modelName: "huihui_ai/Qwen3.8-abliterated:latest",
            contextLength: snapshot?.service.contextLength ?? 262144,
            numParallel: snapshot?.service.numParallel ?? 1,
            idleStopMinutes: snapshot?.service.idleLimitMin ?? 45
        )
    }

    var gpuProfiles: [GpuProfile] {
        snapshot?.gpuProfiles ?? QwenFormatters.fallbackGpuProfiles
    }

    var catalogModels: [CatalogModel] {
        snapshot?.catalog ?? []
    }

    var configuredGpu: String {
        runtimeConfig.gpuType
    }

    var activeGpuLabel: String {
        if currentState == .running, let hw = snapshot?.colab.hardware, !hw.isEmpty {
            return hw
        }
        return configuredGpu
    }

    var activeModelName: String {
        if currentState == .running, let m = snapshot?.publicAPI.modelName, !m.isEmpty {
            return m
        }
        return runtimeConfig.modelName
    }

    var loadedModels: [OllamaModelInfo] {
        snapshot?.publicAPI.loadedModels ?? []
    }

    var installedModels: [OllamaModelInfo] {
        snapshot?.publicAPI.installedModels ?? []
    }

    var activeAccountSummary: AccountSummary? {
        guard let pool = accountPool else { return nil }
        let targetId = pool.runningAccount ?? pool.active
        return pool.accounts.first(where: { $0.id == targetId }) ?? pool.accounts.first(where: { $0.isActive })
    }

    func startLifecycle() {
        requestNotificationPermissionIfNeeded()
        Task {
            await refresh(fast: false)
        }
        startPollingLoop()
    }

    func stopLifecycle() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func reschedulePolling() {
        guard pollTask != nil else { return }
        startPollingLoop()
    }

    private func startPollingLoop() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let interval = self.nextPollIntervalSeconds()
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
                if Task.isCancelled { break }
                if self.autoRefreshInterval == 0 && self.currentState != .starting && !self.isActionInFlight && !self.isModelActionInFlight {
                    continue
                }
                let useFast: Bool
                if self.currentState == .starting || self.isActionInFlight || self.isModelActionInFlight {
                    self.fastCycleCount += 1
                    useFast = (self.fastCycleCount % 3 != 0)
                } else {
                    useFast = false
                }
                await self.refresh(fast: useFast)
            }
        }
    }

    private func nextPollIntervalSeconds() -> Int {
        if currentState == .starting || isActionInFlight || isModelActionInFlight {
            return 6
        }
        if autoRefreshInterval <= 0 {
            return 60
        }
        if currentState == .running {
            return max(10, autoRefreshInterval)
        }
        return max(180, autoRefreshInterval * 4)
    }

    func refresh(fast: Bool = false, force: Bool = false) async {
        if refreshInFlight {
            if force {
                pendingForceFast = (pendingForceFast == false) ? false : fast
            }
            return
        }
        refreshInFlight = true
        isLoading = true
        let gen = stateGeneration
        defer {
            refreshInFlight = false
            isLoading = false
            if let nextFast = pendingForceFast {
                pendingForceFast = nil
                Task { [weak self] in
                    await self?.refresh(fast: nextFast, force: false)
                }
            }
        }

        let args = fast ? ["status-json", "--fast"] : ["status-json"]
        let res = await runHelper(args: args)
        guard gen == stateGeneration else { return }
        guard res.exitCode == 0, let data = res.stdout.data(using: .utf8) else {
            let errText = res.stderr.isEmpty ? (res.stdout.isEmpty ? "脚本执行异常" : res.stdout) : res.stderr
            showToast("状态刷新失败：\(Self.brief(errText))", isError: true)
            return
        }

        do {
            var next = try JSONDecoder().decode(StatusSnapshot.self, from: data)
            if !next.colab.cuFetched, let prev = snapshot, prev.colab.cuBalance != nil {
                next.colab = prev.colab
            }
            if next.config == nil, let prevCfg = snapshot?.config {
                next.config = prevCfg
            }
            if next.gpuProfiles == nil, let prevGpu = snapshot?.gpuProfiles {
                next.gpuProfiles = prevGpu
            }
            if next.catalog == nil, let prevCat = snapshot?.catalog {
                next.catalog = prevCat
            }
            if var nextPool = next.accountPool {
                if let prevPool = accountPool {
                    let prevMap = Dictionary(uniqueKeysWithValues: prevPool.accounts.map { ($0.id, $0) })
                    for i in nextPool.accounts.indices {
                        if !nextPool.accounts[i].cuFetched, let old = prevMap[nextPool.accounts[i].id], old.cuFetched {
                            nextPool.accounts[i].cuFetched = old.cuFetched
                            nextPool.accounts[i].authOk = old.authOk
                            nextPool.accounts[i].cuBalance = old.cuBalance
                            nextPool.accounts[i].usageRate = old.usageRate
                            nextPool.accounts[i].activeAssignments = old.activeAssignments
                            nextPool.accounts[i].eligibleGpus = old.eligibleGpus
                            nextPool.accounts[i].ineligibleGpus = old.ineligibleGpus
                            nextPool.accounts[i].a100Eligible = old.a100Eligible
                            nextPool.accounts[i].tierHint = old.tierHint
                            nextPool.accounts[i].sessionId = old.sessionId
                            nextPool.accounts[i].hardware = old.hardware
                            nextPool.accounts[i].shape = old.shape
                            nextPool.accounts[i].error = old.error
                        }
                    }
                    if nextPool.totalCu == nil {
                        nextPool.totalCu = prevPool.totalCu
                    }
                }
                next.accountPool = nextPool
                accountPool = nextPool
            }
            let prevState = snapshot?.state
            snapshot = next
            lastUpdated = Date()
            handleStateTransition(from: prevState, to: next.state)
        } catch {
            showToast("状态解析失败：\(error.localizedDescription)", isError: true)
        }
    }

    func refreshLogs() async {
        guard !isLogsLoading else { return }
        isLogsLoading = true
        defer { isLogsLoading = false }
        let res = await runHelper(args: ["logs", "160"])
        if res.exitCode == 0 {
            let lines = res.stdout
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if var cur = snapshot {
                cur.logs = lines
                snapshot = cur
            }
            showToast("日志已刷新（\(lines.count) 行）")
        } else {
            let errText = res.stderr.isEmpty ? res.stdout : res.stderr
            showToast("读取日志失败：\(Self.brief(errText))", isError: true)
        }
    }

    // MARK: - Config & Model Catalog

    @discardableResult
    func saveConfig(
        gpu: String? = nil,
        highMem: Bool? = nil,
        model: String? = nil,
        ctx: Int? = nil,
        parallel: Int? = nil,
        idle: Int? = nil
    ) async -> Bool {
        guard !isConfigSaving else { return false }
        isConfigSaving = true
        defer { isConfigSaving = false }

        var args = ["config-set"]
        if let gpu { args.append(contentsOf: ["--gpu", gpu]) }
        if let highMem { args.append(contentsOf: ["--high-mem", highMem ? "1" : "0"]) }
        if let model { args.append(contentsOf: ["--model", model]) }
        if let ctx { args.append(contentsOf: ["--ctx", String(ctx)]) }
        if let parallel { args.append(contentsOf: ["--parallel", String(parallel)]) }
        if let idle { args.append(contentsOf: ["--idle", String(idle)]) }

        let res = await runHelper(args: args)
        guard let data = res.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ConfigSetResult.self, from: data) else {
            let errText = res.stderr.isEmpty ? res.stdout : res.stderr
            showToast("保存配置失败：\(Self.brief(errText))", isError: true)
            return false
        }
        if decoded.ok, let cfg = decoded.config {
            if var cur = snapshot {
                cur.config = cfg
                snapshot = cur
            }
            if decoded.restartRequired == true {
                showToast("配置已保存（显卡/参数将在下次重启生效）")
            } else {
                showToast("配置已保存：\(cfg.gpuType) · \(QwenFormatters.shortModelName(cfg.modelName))")
            }
            return true
        }
        showToast("保存失败：\(decoded.error ?? "参数无效")", isError: true)
        return false
    }

    func addCatalogModel(
        model: String,
        label: String,
        category: String,
        sizeGb: Double,
        minGpu: String,
        ctx: Int,
        notes: String
    ) async -> Result<CatalogModel, SimpleError> {
        let args = [
            "catalog-add",
            "--model", model,
            "--label", label,
            "--category", category,
            "--size-gb", String(format: "%.1f", sizeGb),
            "--min-gpu", minGpu,
            "--ctx", String(ctx),
            "--notes", notes,
        ]
        let res = await runHelper(args: args)
        guard let data = res.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(CatalogUpdateResult.self, from: data) else {
            let errText = res.stderr.isEmpty ? res.stdout : res.stderr
            return .failure(SimpleError(Self.brief(errText)))
        }
        if decoded.ok, let entry = decoded.entry {
            if var cur = snapshot, let cat = decoded.catalog {
                cur.catalog = cat
                snapshot = cur
            }
            showToast("已添加自定义模型 \(entry.label)")
            return .success(entry)
        }
        return .failure(SimpleError(decoded.error ?? "添加模型失败"))
    }

    func removeCatalogModel(id: String) async {
        let res = await runHelper(args: ["catalog-remove", id])
        guard let data = res.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(CatalogUpdateResult.self, from: data) else {
            showToast("移除自定义模型失败", isError: true)
            return
        }
        if decoded.ok {
            if var cur = snapshot, let cat = decoded.catalog {
                cur.catalog = cat
                snapshot = cur
            }
            showToast("已移除自定义模型 \(QwenFormatters.shortModelName(id))")
        } else {
            showToast("移除失败：\(decoded.error ?? "未知错误")", isError: true)
        }
    }

    // MARK: - Live Online Model Search (Ollama & HuggingFace GGUF)

    func onlineCacheKey(source: CatalogSourceMode, modelId: String) -> String {
        let prefix = (source == .hfOnline) ? "hf" : "ollama"
        return "\(prefix):\(modelId)"
    }

    func searchOnlineModels(source: CatalogSourceMode, query: String) async {
        guard source == .ollamaOnline || source == .hfOnline else { return }
        isSearchingOnline = true
        onlineSearchError = nil
        defer { isSearchingOnline = false }

        let cmd = (source == .hfOnline) ? "search-hf" : "search-ollama"
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let args = trimmed.isEmpty ? [cmd] : [cmd, trimmed]
        let res = await runHelper(args: args)

        guard let data = res.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(OnlineSearchResponse.self, from: data) else {
            let errText = res.stderr.isEmpty ? res.stdout : res.stderr
            onlineSearchError = "在线搜索失败：\(Self.brief(errText))"
            return
        }
        if decoded.ok {
            if source == .hfOnline {
                onlineHfResults = decoded.results
            } else {
                onlineOllamaResults = decoded.results
            }
        } else {
            onlineSearchError = decoded.error ?? "在线搜索返回异常"
        }
    }

    func fetchOnlineTags(source: CatalogSourceMode, modelId: String, force: Bool = false) async {
        guard source == .ollamaOnline || source == .hfOnline else { return }
        let key = onlineCacheKey(source: source, modelId: modelId)
        if !force && onlineTagsCache[key] != nil {
            return
        }
        if loadingTagsKeys.contains(key) {
            return
        }
        loadingTagsKeys.insert(key)
        tagsErrorByKey.removeValue(forKey: key)
        defer { loadingTagsKeys.remove(key) }

        let cmd = (source == .hfOnline) ? "hf-quants" : "ollama-tags"
        let res = await runHelper(args: [cmd, modelId])
        guard let data = res.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(OnlineTagsResponse.self, from: data) else {
            let errText = res.stderr.isEmpty ? res.stdout : res.stderr
            tagsErrorByKey[key] = "解析版本失败：\(Self.brief(errText))"
            return
        }
        if decoded.ok {
            onlineTagsCache[key] = decoded.tags
        } else {
            tagsErrorByKey[key] = decoded.error ?? "获取版本列表失败"
        }
    }

    // MARK: - Live Ollama Model Hot-Swap

    func cancelModelAction() {
        guard isModelActionInFlight else { return }
        modelActionCancelled = true
        if let proc = activeModelProcess, proc.isRunning {
            proc.terminate()
        }
        activeModelProcess = nil
        pullProgress = nil
        pullDetailText = nil
        showToast("已取消当前模型操作")
    }

    @discardableResult
    func pullModel(_ modelId: String) async -> Bool {
        guard !isModelActionInFlight else { return false }
        isModelActionInFlight = true
        modelActionCancelled = false
        pullProgress = nil
        pullDetailText = "连接端点并准备拉取…"
        modelActionLabel = "正在下载模型 \(QwenFormatters.shortModelName(modelId))…"
        defer {
            isModelActionInFlight = false
            activeModelProcess = nil
            modelActionLabel = nil
            pullProgress = nil
            pullDetailText = nil
        }

        var finalDone: PullProgressEvent? = nil
        let res = await runHelperStreaming(
            args: ["model-pull", modelId],
            onProcess: { [weak self] proc in
                Task { @MainActor in
                    self?.activeModelProcess = proc
                }
            },
            onLine: { [weak self] line in
                guard let self,
                      let data = line.data(using: .utf8),
                      let ev = try? JSONDecoder().decode(PullProgressEvent.self, from: data) else {
                    return
                }
                if ev.type == "progress" {
                    if let pct = ev.pct {
                        self.pullProgress = max(0, min(1, pct / 100.0))
                        let doneStr = QwenFormatters.bytesText(ev.completed)
                        let totStr = QwenFormatters.bytesText(ev.total)
                        let spd = ev.speedMbS ?? 0
                        let spdStr = spd > 0.1 ? String(format: " · %.1f MB/s", spd) : ""
                        self.pullDetailText = String(format: "%.0f%% · %@ / %@%@", pct, doneStr, totStr, spdStr)
                    } else if let st = ev.status {
                        self.pullDetailText = st
                    }
                } else if ev.type == "done" {
                    finalDone = ev
                }
            }
        )

        if modelActionCancelled {
            return false
        }

        if finalDone == nil {
            for line in res.stdout.components(separatedBy: .newlines).reversed() {
                if let data = line.data(using: .utf8),
                   let ev = try? JSONDecoder().decode(PullProgressEvent.self, from: data),
                   ev.type == "done" {
                    finalDone = ev
                    break
                }
            }
        }

        if let done = finalDone {
            if done.ok == true {
                showToast("模型 \(QwenFormatters.shortModelName(modelId)) 拉取完成")
                await refresh(fast: true, force: true)
                return true
            }
            showToast("拉取失败：\(done.error ?? "未知错误")", isError: true)
            return false
        }

        let errText = res.stderr.isEmpty ? res.stdout : res.stderr
        showToast("拉取失败：\(Self.brief(errText))", isError: true)
        return false
    }

    @discardableResult
    func loadModel(_ modelId: String, recommendedCtx: Int? = nil) async -> Bool {
        guard !isModelActionInFlight else { return false }
        isModelActionInFlight = true
        modelActionCancelled = false
        pullProgress = nil
        pullDetailText = "正在释放旧模型并装载到 GPU 显存…"
        modelActionLabel = "正在将 \(QwenFormatters.shortModelName(modelId)) 加载到显存…"
        defer {
            isModelActionInFlight = false
            activeModelProcess = nil
            modelActionLabel = nil
            pullDetailText = nil
        }

        var args = ["model-load", modelId]
        if let rec = recommendedCtx {
            let effCtx = min(runtimeConfig.contextLength, max(4096, rec))
            args.append(contentsOf: ["--ctx", String(effCtx)])
        }

        let res = await runHelperStreaming(
            args: args,
            onProcess: { [weak self] proc in
                Task { @MainActor in
                    self?.activeModelProcess = proc
                }
            },
            onLine: { _ in }
        )
        if modelActionCancelled {
            return false
        }
        if let data = res.stdout.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(ModelActionResult.self, from: data) {
            if decoded.ok {
                let short = QwenFormatters.shortModelName(modelId)
                let ctxTag = QwenFormatters.contextTag(decoded.contextLength ?? runtimeConfig.contextLength)
                if let offload = decoded.gpuOffloadPct, offload < 100 {
                    showToast("已加载 \(short)（仅 \(offload)% 在显存，部分落入 CPU）", isError: true)
                } else {
                    showToast("已切换模型：\(short)（\(ctxTag)）")
                }
                await refresh(fast: true, force: true)
                if autoSyncMagpie {
                    Task { await self.syncMagpie(silentSuccess: true) }
                }
                return true
            }
            showToast("加载失败：\(decoded.error ?? "显存或模型错误")", isError: true)
            return false
        }
        let errText = res.stderr.isEmpty ? res.stdout : res.stderr
        showToast("加载失败：\(Self.brief(errText))", isError: true)
        return false
    }

    func pullAndLoadModel(_ modelId: String, recommendedCtx: Int? = nil) async {
        guard !isModelActionInFlight else { return }
        let alreadyInstalled = installedModels.contains { QwenFormatters.modelsEqual($0.name, modelId) }
        if !alreadyInstalled {
            let pulled = await pullModel(modelId)
            guard pulled else { return }
        }
        _ = await loadModel(modelId, recommendedCtx: recommendedCtx)
    }

    func unloadModel(_ modelId: String) async {
        guard !isModelActionInFlight else { return }
        isModelActionInFlight = true
        modelActionLabel = "正在卸载 \(QwenFormatters.shortModelName(modelId)) 显存…"
        defer {
            isModelActionInFlight = false
            modelActionLabel = nil
        }

        let res = await runHelper(args: ["model-unload", modelId])
        if res.exitCode == 0 {
            showToast("已释放 \(QwenFormatters.shortModelName(modelId)) 显存")
            await refresh(fast: true, force: true)
        } else {
            showToast("卸载失败", isError: true)
        }
    }

    func deleteInstalledModel(_ modelId: String) async {
        guard !isModelActionInFlight else { return }
        isModelActionInFlight = true
        modelActionLabel = "正在清理缓存 \(QwenFormatters.shortModelName(modelId))…"
        defer {
            isModelActionInFlight = false
            modelActionLabel = nil
        }

        let res = await runHelper(args: ["model-delete", modelId])
        if res.exitCode == 0 {
            showToast("已从 Colab 磁盘删除 \(QwenFormatters.shortModelName(modelId))")
            await refresh(fast: true, force: true)
            if autoSyncMagpie {
                Task { await self.syncMagpie(silentSuccess: true) }
            }
        } else {
            showToast("删除缓存失败", isError: true)
        }
    }

    func syncMagpie(silentSuccess: Bool = false) async {
        guard !isSyncingMagpie else { return }
        isSyncingMagpie = true
        defer { isSyncingMagpie = false }
        let res = await runHelper(args: ["sync-magpie"])
        if let data = res.stdout.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(MagpieSyncResult.self, from: data) {
            if decoded.ok {
                if !silentSuccess {
                    showToast(decoded.message ?? "已同步模型目录到 Magpie")
                }
            } else {
                showToast("同步 Magpie 失败：\(decoded.error ?? "未知错误")", isError: true)
            }
        } else {
            let errText = res.stderr.isEmpty ? res.stdout : res.stderr
            showToast("同步 Magpie 失败：\(Self.brief(errText))", isError: true)
        }
    }

    func saveAndRestartWithConfig(gpu: String, highMem: Bool, ctx: Int, parallel: Int, idle: Int) async {
        guard !isActionInFlight && !isModelActionInFlight && !isConfigSaving else { return }
        let saved = await saveConfig(gpu: gpu, highMem: highMem, ctx: ctx, parallel: parallel, idle: idle)
        guard saved else { return }
        if currentState == .running || currentState == .starting {
            await stopInstance()
        }
        selectedTab = .dashboard
        await startInstance()
    }

    // MARK: - Multi-account pool actions

    func refreshAccounts() async {
        guard !isAccountsLoading else { return }
        isAccountsLoading = true
        defer { isAccountsLoading = false }
        let res = await runHelper(args: ["accounts-json"])
        guard res.exitCode == 0, let data = res.stdout.data(using: .utf8),
              let pool = try? JSONDecoder().decode(AccountPoolSnapshot.self, from: data) else {
            let errText = res.stderr.isEmpty ? res.stdout : res.stderr
            showToast("查询账号池失败：\(Self.brief(errText))", isError: true)
            return
        }
        accountPool = pool
        if var cur = snapshot {
            cur.accountPool = pool
            snapshot = cur
        }
    }

    func beginAddAccount(label: String) async -> Result<String, SimpleError> {
        let res = await runHelper(args: ["account-auth-start", label])
        guard res.exitCode == 0, let data = res.stdout.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(AuthStartResult.self, from: data),
              parsed.ok, let urlStr = parsed.authUrl else {
            let err = res.stderr.isEmpty ? res.stdout : res.stderr
            return .failure(SimpleError(Self.brief(err)))
        }
        if let url = URL(string: urlStr) {
            NSWorkspace.shared.open(url)
        }
        return .success(urlStr)
    }

    func finishAddAccount(code: String, alias: String, label: String, activate: Bool) async -> Result<AccountSummary, SimpleError> {
        var args = ["account-auth-finish", alias, label]
        if activate {
            args.append("--activate")
        }
        let res = await runHelper(args: args, stdin: code + "\n")
        guard let data = res.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(AuthFinishResult.self, from: data) else {
            let err = res.stderr.isEmpty ? res.stdout : res.stderr
            return .failure(SimpleError(Self.brief(err)))
        }
        if decoded.ok, let acc = decoded.account {
            await refreshAccounts()
            await refresh(fast: false, force: true)
            showToast(decoded.updated == true ? "已更新账号 \(acc.email)" : "已添加账号 \(acc.email)")
            return .success(acc)
        }
        return .failure(SimpleError(decoded.error ?? "添加账号失败"))
    }

    func switchAccount(id: String, stopFirst: Bool) async {
        guard !isAccountActionInFlight else { return }
        isAccountActionInFlight = true
        if stopFirst {
            userTriggeredStop = true
            isActionInFlight = true
            actionLabel = "正在停止旧实例并切换账号..."
        }
        defer {
            isAccountActionInFlight = false
            isActionInFlight = false
            actionLabel = nil
        }

        var args = ["account-switch", id]
        if stopFirst {
            args.append("--stop-first")
        }
        let res = await runHelper(args: args)
        if res.exitCode == 0 {
            stateGeneration += 1
            reschedulePolling()
            showToast("已切换当前账号为 \(id)")
            await refreshAccounts()
            await refresh(fast: false, force: true)
        } else {
            userTriggeredStop = false
            let msg: String
            if let data = res.stdout.data(using: .utf8),
               let act = try? JSONDecoder().decode(ActionResponse.self, from: data),
               let m = act.message ?? act.error {
                msg = m
            } else {
                msg = Self.brief(res.stderr.isEmpty ? res.stdout : res.stderr)
            }
            showToast("切换账号失败：\(msg)", isError: true)
        }
    }

    func setAccountEnabled(id: String, enabled: Bool) async {
        let res = await runHelper(args: ["account-toggle", id, enabled ? "true" : "false"])
        if res.exitCode == 0 {
            await refreshAccounts()
            showToast(enabled ? "已启用账号 \(id)" : "已禁用账号 \(id)")
        } else {
            showToast("更新账号状态失败", isError: true)
        }
    }

    func removeAccount(id: String) async {
        guard !isAccountActionInFlight else { return }
        isAccountActionInFlight = true
        defer { isAccountActionInFlight = false }
        let res = await runHelper(args: ["account-remove", id])
        if res.exitCode == 0 {
            showToast("已移除账号 \(id)")
            await refreshAccounts()
            await refresh(fast: false, force: true)
        } else {
            let msg: String
            if let data = res.stdout.data(using: .utf8),
               let act = try? JSONDecoder().decode(ActionResponse.self, from: data),
               let m = act.message ?? act.error {
                msg = m
            } else {
                msg = Self.brief(res.stderr.isEmpty ? res.stdout : res.stderr)
            }
            showToast("移除失败：\(msg)", isError: true)
        }
    }

    func setAutoFailover(_ enabled: Bool) async {
        let res = await runHelper(args: ["pool-config", "--auto-failover", enabled ? "true" : "false"])
        if res.exitCode == 0 {
            await refreshAccounts()
            showToast(enabled ? "已开启自动切换备用账号" : "已关闭自动切换")
        } else {
            showToast("设置自动切换失败", isError: true)
        }
    }

    func setPoolMinCu(_ minCu: Double) async {
        let res = await runHelper(args: ["pool-config", "--min-cu", String(format: "%.1f", minCu)])
        if res.exitCode == 0 {
            await refreshAccounts()
            showToast("已设置低余额换号阈值：\(Int(minCu)) CU")
        } else {
            showToast("设置余额阈值失败", isError: true)
        }
    }

    func renameAccount(id: String, label: String) async {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isAccountActionInFlight else { return }
        isAccountActionInFlight = true
        defer { isAccountActionInFlight = false }
        let res = await runHelper(args: ["account-update", id, "--label", trimmed])
        if res.exitCode == 0 {
            await refreshAccounts()
            showToast("已修改账号备注为 \(trimmed)")
        } else {
            showToast("修改备注失败", isError: true)
        }
    }

    func moveAccountPriority(id: String, moveUp: Bool) async {
        guard let accounts = accountPool?.accounts, !isAccountActionInFlight else { return }
        guard let idx = accounts.firstIndex(where: { $0.id == id }) else { return }
        let targetIdx = moveUp ? idx - 1 : idx + 1
        guard targetIdx >= 0, targetIdx < accounts.count else { return }
        let cur = accounts[idx]
        let peer = accounts[targetIdx]
        var pCur = peer.priority
        var pPeer = cur.priority
        if pCur == pPeer {
            pCur = moveUp ? max(1, cur.priority - 1) : cur.priority + 1
            pPeer = moveUp ? cur.priority : max(1, cur.priority)
        }

        isAccountActionInFlight = true
        defer { isAccountActionInFlight = false }
        let r1 = await runHelper(args: ["account-update", cur.id, "--priority", String(pCur)])
        let r2 = await runHelper(args: ["account-update", peer.id, "--priority", String(pPeer)])
        if r1.exitCode == 0 && r2.exitCode == 0 {
            await refreshAccounts()
            showToast("已调整账号 \(cur.label) 启动优先级")
        } else {
            showToast("调整优先级失败", isError: true)
        }
    }

    // MARK: - Instance control

    func liveUptime(at now: Date) -> Int {
        guard let snap = snapshot, snap.service.uptimeSeconds > 0 else { return 0 }
        let drift = lastUpdated.map { max(0, Int(now.timeIntervalSince($0))) } ?? 0
        return snap.service.uptimeSeconds + drift
    }

    static func brief(_ text: String, limit: Int = 90) -> String {
        let oneLine = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .last ?? "未知错误"
        return oneLine.count > limit ? String(oneLine.prefix(limit)) + "…" : oneLine
    }

    func startInstance() async {
        guard !isActionInFlight else { return }
        userTriggeredStop = false
        isActionInFlight = true
        let targetGpu = configuredGpu
        let targetModel = configuredModelShortName
        actionLabel = "正在下发启动指令（\(targetGpu) · \(targetModel)）..."
        fastCycleCount = 0

        let res = await runHelper(args: ["start"])
        if res.exitCode == 0 && res.stdout.contains("STARTED") {
            stateGeneration += 1
            let cur = snapshot
            let cfg = runtimeConfig
            snapshot = StatusSnapshot(
                state: .starting,
                error: "",
                checkedAt: Int(Date().timeIntervalSince1970),
                fastMode: true,
                service: ServiceInfo(
                    active: "activating",
                    uptimeSeconds: 0,
                    idleLimitMin: cfg.idleStopMinutes,
                    contextLength: cfg.contextLength,
                    numParallel: cfg.numParallel
                ),
                config: cfg,
                gpuProfiles: cur?.gpuProfiles,
                catalog: cur?.catalog,
                colab: cur?.colab ?? ColabInfo(cuFetched: false, cuBalance: nil, usageRate: nil, activeAssignments: nil, sessionId: nil, hardware: nil, shape: nil, accountId: nil, accountEmail: nil, accountLabel: nil, tierHint: nil, eligibleGpus: nil, a100Eligible: nil),
                accountPool: cur?.accountPool,
                publicAPI: PublicAPIInfo(
                    reachable: false,
                    httpCode: 0,
                    latencyMs: 0,
                    modelName: cfg.modelName,
                    parameterSize: "--",
                    quantization: "--",
                    contextLength: cfg.contextLength,
                    runner: nil,
                    vramBytes: nil,
                    loadedModels: nil,
                    installedModels: nil
                ),
                heartbeat: nil,
                boot: BootInfo(stage: 1, stageLabel: "选择可用账号并申请 \(targetGpu)", detail: "已启动 colab-qwen.service，正在申请 \(targetGpu) 并准备部署 \(cfg.modelName)..."),
                lastStop: nil,
                logs: cur?.logs ?? []
            )
            showToast("已发起启动 \(targetGpu) · \(targetModel)，就绪后将通知")
            isActionInFlight = false
            actionLabel = nil
            reschedulePolling()
            await refresh(fast: true, force: true)
        } else {
            isActionInFlight = false
            actionLabel = nil
            showToast("启动失败：\(Self.brief(res.stderr.isEmpty ? res.stdout : res.stderr))", isError: true)
        }
    }

    var configuredModelShortName: String {
        QwenFormatters.shortModelName(runtimeConfig.modelName)
    }

    func stopInstance() async {
        guard !isActionInFlight else { return }
        userTriggeredStop = true
        isActionInFlight = true
        actionLabel = "正在停止并释放 \(activeGpuLabel)..."

        let res = await runHelper(args: ["stop"])
        isActionInFlight = false
        actionLabel = nil
        if res.exitCode == 0 {
            stateGeneration += 1
            showToast("已停止并释放 \(activeGpuLabel)，停止消耗 CU")
            reschedulePolling()
            await refresh(fast: false, force: true)
        } else {
            userTriggeredStop = false
            let errText = res.stderr.isEmpty ? res.stdout : res.stderr
            showToast("停机指令执行异常：\(Self.brief(errText))", isError: true)
        }
    }

    func runProbe() async {
        guard !isProbing else { return }
        isProbing = true
        defer { isProbing = false }
        let res = await runHelper(args: ["probe"])
        if res.exitCode == 0, let data = res.stdout.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(ProbeResult.self, from: data) {
            probeResult = decoded
            if decoded.reachable {
                showToast("探活成功：HTTP \(decoded.httpCode)（\(decoded.latencyMs) ms）")
            } else {
                showToast("端点暂未就绪（HTTP \(decoded.httpCode)）", isError: true)
            }
        } else {
            showToast("探活请求失败", isError: true)
        }
    }

    func runChatTest(model: String? = nil, prompt: String? = nil, maxTokens: Int? = nil) async {
        guard !isTestingChat else { return }
        isTestingChat = true
        defer { isTestingChat = false }
        var args = ["test-chat", model ?? ""]
        let trimmedPrompt = (prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrompt.isEmpty || maxTokens != nil {
            args.append(trimmedPrompt)
            if let maxTokens {
                args.append(String(maxTokens))
            }
        }
        let res = await runHelper(args: args)
        if res.exitCode == 0, let data = res.stdout.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(ChatTestResult.self, from: data) {
            chatTestResult = decoded
            if decoded.ok {
                let speedStr = decoded.tokensPerSec.map { String(format: " · %.1f tok/s", $0) } ?? ""
                showToast("推理通过（\(decoded.latencyMs) ms\(speedStr)）")
            } else {
                showToast("推理测试失败：\(decoded.error)", isError: true)
            }
        } else {
            showToast("推理测试执行失败", isError: true)
        }
    }

    func copyToClipboard(_ text: String, label: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        showToast("已复制\(label)")
    }

    func openTerminalLiveLogs() {
        let sshScript = "\(repoDir)/scripts/ssh-vps.sh"
        let shellCmd = "\(shellQuote(sshScript)) 'journalctl -u colab-qwen.service -f -a'"
        let ghosttyBin = "\(NSHomeDirectory())/Applications/Ghostty.app/Contents/MacOS/ghostty"
        if FileManager.default.isExecutableFile(atPath: ghosttyBin) {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: ghosttyBin)
            task.arguments = ["-e", "/bin/bash", "-lc", shellCmd]
            try? task.run()
            showToast("已在 Ghostty 打开实时日志")
            return
        }
        let escaped = shellCmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "tell application \"Terminal\"\nactivate\ndo script \"\(escaped)\"\nend tell"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", appleScript]
        try? p.run()
        showToast("已在 Terminal 打开实时日志")
    }

    func showToast(_ message: String, isError: Bool = false) {
        toastTask?.cancel()
        toastMessage = message
        toastIsError = isError
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if !Task.isCancelled {
                self?.toastMessage = nil
            }
        }
    }

    private func handleStateTransition(from oldState: InstanceState?, to newState: InstanceState) {
        guard let oldState, oldState != newState else { return }
        reschedulePolling()
        let gpuName = activeGpuLabel
        let modelShort = QwenFormatters.shortModelName(activeModelName)
        if oldState == .starting && newState == .running {
            let ctxTag = QwenFormatters.contextTag(snapshot?.publicAPI.contextLength ?? snapshot?.service.contextLength)
            sendNotification(
                title: "Colab Studio 已就绪",
                body: "\(gpuName) · \(modelShort)（\(ctxTag) 上下文）已上线，端点可直接调用",
                sound: "Glass"
            )
            showToast("\(gpuName) · \(modelShort) 已就绪")
        } else if oldState == .running && newState == .stopped {
            if !userTriggeredStop {
                sendNotification(
                    title: "Colab Studio 已停机",
                    body: (snapshot?.lastStop?.label).map { "Colab 实例已释放（\($0)），停止消耗 CU" } ?? "Colab 实例已释放，当前停止消耗 CU",
                    sound: "Pop"
                )
            }
            userTriggeredStop = false
        } else if oldState == .starting && newState == .stopped {
            if !userTriggeredStop {
                sendNotification(
                    title: "Colab Studio 启动未完成",
                    body: "服务在就绪前退出了：\(snapshot?.lastStop?.label ?? "请打开应用查看日志")",
                    sound: "Basso"
                )
                showToast("启动未完成，请查看日志", isError: true)
            }
            userTriggeredStop = false
        }
    }

    private func requestNotificationPermissionIfNeeded() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func sendNotification(title: String, body: String, sound: String?) {
        guard notificationsEnabled else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                content.sound = sound != nil ? .default : nil
                let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
                UNUserNotificationCenter.current().add(req)
            } else {
                Task { @MainActor in
                    self?.fallbackOsascriptNotification(title: title, body: body, sound: sound)
                }
            }
        }
    }

    private func fallbackOsascriptNotification(title: String, body: String, sound: String?) {
        let sanitize: (String) -> String = { s in
            s.replacingOccurrences(of: "\\", with: "\\\\")
             .replacingOccurrences(of: "\"", with: "\\\"")
             .replacingOccurrences(of: "\r\n", with: " ")
             .replacingOccurrences(of: "\n", with: " ")
             .replacingOccurrences(of: "\r", with: " ")
        }
        let t = sanitize(title)
        let b = sanitize(body)
        var script = "display notification \"\(b)\" with title \"\(t)\""
        if let sound {
            script += " sound name \"\(sanitize(sound))\""
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        try? p.run()
    }

    private func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func runHelper(args: [String], stdin: String? = nil) async -> (exitCode: Int32, stdout: String, stderr: String) {
        let path = helperPath
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/bash")
                proc.arguments = [path] + args

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                var inPipe: Pipe?
                if stdin != nil {
                    let p = Pipe()
                    proc.standardInput = p
                    inPipe = p
                }

                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: (127, "", error.localizedDescription))
                    return
                }

                if let stdin, let inPipe {
                    if let data = stdin.data(using: .utf8) {
                        inPipe.fileHandleForWriting.write(data)
                    }
                    try? inPipe.fileHandleForWriting.close()
                }

                let group = DispatchGroup()
                var outData = Data()
                var errData = Data()

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                proc.waitUntilExit()
                group.wait()

                let stdout = String(data: outData, encoding: .utf8) ?? ""
                let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                continuation.resume(returning: (proc.terminationStatus, stdout, stderr))
            }
        }
    }

    private func runHelperStreaming(
        args: [String],
        onProcess: @escaping @Sendable (Process) -> Void,
        onLine: @escaping @MainActor @Sendable (String) -> Void
    ) async -> (exitCode: Int32, stdout: String, stderr: String) {
        let path = helperPath
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/bash")
                proc.arguments = [path] + args

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: (127, "", error.localizedDescription))
                    return
                }

                onProcess(proc)

                let errGroup = DispatchGroup()
                var errData = Data()
                errGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    errGroup.leave()
                }

                var allOut = Data()
                var lineBuffer = Data()
                let reader = outPipe.fileHandleForReading
                let newlineByte = UInt8(ascii: "\n")

                while true {
                    let chunk = reader.availableData
                    if chunk.isEmpty {
                        break
                    }
                    allOut.append(chunk)
                    lineBuffer.append(chunk)
                    while let nlIdx = lineBuffer.firstIndex(of: newlineByte) {
                        let lineData = lineBuffer.prefix(upTo: nlIdx)
                        lineBuffer.removeSubrange(...nlIdx)
                        if let line = String(data: lineData, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines),
                           !line.isEmpty {
                            Task { @MainActor in
                                onLine(line)
                            }
                        }
                    }
                }

                if !lineBuffer.isEmpty,
                   let rem = String(data: lineBuffer, encoding: .utf8)?
                       .trimmingCharacters(in: .whitespacesAndNewlines),
                   !rem.isEmpty {
                    Task { @MainActor in
                        onLine(rem)
                    }
                }

                proc.waitUntilExit()
                errGroup.wait()

                let stdout = String(data: allOut, encoding: .utf8) ?? ""
                let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                continuation.resume(returning: (proc.terminationStatus, stdout, stderr))
            }
        }
    }
}
