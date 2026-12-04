import Foundation

enum InstanceState: String, Codable, Sendable {
    case running
    case starting
    case stopped
    case error
    case loading

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = InstanceState(rawValue: raw) ?? .error
    }
}

struct ServiceInfo: Codable, Sendable {
    let active: String
    let uptimeSeconds: Int
    let idleLimitMin: Int
    let contextLength: Int
    let numParallel: Int

    enum CodingKeys: String, CodingKey {
        case active
        case uptimeSeconds = "uptime_seconds"
        case idleLimitMin = "idle_limit_min"
        case contextLength = "context_length"
        case numParallel = "num_parallel"
    }
}

struct RuntimeConfig: Codable, Sendable, Equatable {
    var gpuType: String
    var highMem: Bool
    var modelName: String
    var contextLength: Int
    var numParallel: Int
    var idleStopMinutes: Int

    enum CodingKeys: String, CodingKey {
        case gpuType = "gpu_type"
        case highMem = "high_mem"
        case modelName = "model_name"
        case contextLength = "context_length"
        case numParallel = "num_parallel"
        case idleStopMinutes = "idle_stop_minutes"
    }
}

struct GpuProfile: Codable, Sendable, Identifiable {
    let id: String
    let name: String
    let vramGb: Int
    let tier: String
    let cuHint: String
    let supportsHighMem: Bool
    let desc: String

    enum CodingKeys: String, CodingKey {
        case id, name, tier, desc
        case vramGb = "vram_gb"
        case cuHint = "cu_hint"
        case supportsHighMem = "supports_high_mem"
    }
}

struct CatalogModel: Codable, Sendable, Identifiable {
    let id: String
    let label: String
    let category: String
    let sizeGb: Double
    let minGpu: String
    let recommendedCtx: Int
    let builtin: Bool
    let notes: String

    enum CodingKeys: String, CodingKey {
        case id, label, category, builtin, notes
        case sizeGb = "size_gb"
        case minGpu = "min_gpu"
        case recommendedCtx = "recommended_ctx"
    }
}

struct OllamaModelInfo: Codable, Sendable, Identifiable {
    var id: String { name }
    let name: String
    let parameterSize: String?
    let quantization: String?
    let contextLength: Int?
    let runner: String?
    let vramBytes: Int64?

    enum CodingKeys: String, CodingKey {
        case name
        case parameterSize = "parameter_size"
        case quantization
        case contextLength = "context_length"
        case runner
        case vramBytes = "vram_bytes"
    }
}

struct PublicAPIInfo: Codable, Sendable {
    let reachable: Bool
    let httpCode: Int
    let latencyMs: Int
    let modelName: String
    let parameterSize: String
    let quantization: String
    let contextLength: Int?
    let runner: String?
    let vramBytes: Int64?
    let loadedModels: [OllamaModelInfo]?
    let installedModels: [OllamaModelInfo]?

    enum CodingKeys: String, CodingKey {
        case reachable
        case httpCode = "http_code"
        case latencyMs = "latency_ms"
        case modelName = "model_name"
        case parameterSize = "parameter_size"
        case quantization
        case contextLength = "context_length"
        case runner
        case vramBytes = "vram_bytes"
        case loadedModels = "loaded_models"
        case installedModels = "installed_models"
    }
}

struct ColabInfo: Codable, Sendable {
    let cuFetched: Bool
    let cuBalance: Double?
    let usageRate: Double?
    let activeAssignments: Int?
    let sessionId: String?
    let hardware: String?
    let shape: String?
    let accountId: String?
    let accountEmail: String?
    let accountLabel: String?
    let tierHint: String?
    let eligibleGpus: [String]?
    let a100Eligible: Bool?

    enum CodingKeys: String, CodingKey {
        case cuFetched = "cu_fetched"
        case cuBalance = "cu_balance"
        case usageRate = "usage_rate"
        case activeAssignments = "active_assignments"
        case sessionId = "session_id"
        case hardware
        case shape
        case accountId = "account_id"
        case accountEmail = "account_email"
        case accountLabel = "account_label"
        case tierHint = "tier_hint"
        case eligibleGpus = "eligible_gpus"
        case a100Eligible = "a100_eligible"
    }
}

struct AccountSummary: Codable, Sendable, Identifiable {
    let id: String
    let email: String
    let label: String
    let enabled: Bool
    let priority: Int
    let minCu: Double?
    let addedAt: String
    let isActive: Bool
    let isRunning: Bool
    var cuFetched: Bool
    var authOk: Bool
    var cuBalance: Double?
    var usageRate: Double?
    var activeAssignments: Int?
    var eligibleGpus: [String]
    var ineligibleGpus: [String]
    var a100Eligible: Bool
    var tierHint: String
    var sessionId: String?
    var hardware: String?
    var shape: String?
    var error: String

    enum CodingKeys: String, CodingKey {
        case id, email, label, enabled, priority
        case minCu = "min_cu"
        case addedAt = "added_at"
        case isActive = "is_active"
        case isRunning = "is_running"
        case cuFetched = "cu_fetched"
        case authOk = "auth_ok"
        case cuBalance = "cu_balance"
        case usageRate = "usage_rate"
        case activeAssignments = "active_assignments"
        case eligibleGpus = "eligible_gpus"
        case ineligibleGpus = "ineligible_gpus"
        case a100Eligible = "a100_eligible"
        case tierHint = "tier_hint"
        case sessionId = "session_id"
        case hardware, shape, error
    }
}

struct AccountPoolSnapshot: Codable, Sendable {
    let active: String?
    let runningAccount: String?
    let serviceActive: String
    let autoFailover: Bool
    let minCu: Double
    var totalCu: Double?
    var accounts: [AccountSummary]

    enum CodingKeys: String, CodingKey {
        case active
        case runningAccount = "running_account"
        case serviceActive = "service_active"
        case autoFailover = "auto_failover"
        case minCu = "min_cu"
        case totalCu = "total_cu"
        case accounts
    }
}

struct AuthStartResult: Codable, Sendable {
    let ok: Bool
    let authUrl: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case authUrl = "auth_url"
        case error
    }
}

struct AuthFinishResult: Codable, Sendable {
    let ok: Bool
    let updated: Bool?
    let activated: Bool?
    let account: AccountSummary?
    let error: String?
}

struct ActionResponse: Codable, Sendable {
    let ok: Bool
    let error: String?
    let message: String?
}

struct ConfigSetResult: Codable, Sendable {
    let ok: Bool
    let config: RuntimeConfig?
    let restartRequired: Bool?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, config, error
        case restartRequired = "restart_required"
    }
}

struct CatalogUpdateResult: Codable, Sendable {
    let ok: Bool
    let entry: CatalogModel?
    let removed: String?
    let catalog: [CatalogModel]?
    let error: String?
}

struct ModelActionResult: Codable, Sendable {
    let ok: Bool
    let model: String?
    let message: String?
    let error: String?
    let contextLength: Int?
    let gpuOffloadPct: Int?

    enum CodingKeys: String, CodingKey {
        case ok, model, message, error
        case contextLength = "context_length"
        case gpuOffloadPct = "gpu_offload_pct"
    }
}

struct PullProgressEvent: Codable, Sendable {
    let type: String
    let status: String?
    let completed: Int64?
    let total: Int64?
    let pct: Double?
    let speedMbS: Double?
    let ok: Bool?
    let model: String?
    let message: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case type, status, completed, total, pct, ok, model, message, error
        case speedMbS = "speed_mb_s"
    }
}

struct MagpieSyncResult: Codable, Sendable {
    let ok: Bool
    let models: [String]?
    let message: String?
    let error: String?
}

struct SimpleError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct HeartbeatInfo: Codable, Sendable {
    let timestampUtc: String
    let step: String
    let ollamaOk: Bool
    let cloudflaredOk: Bool
    let idleMin: Int
    let idleLimitMin: Int
    let gpuPct: Int
    let vramUsedMib: Int
    let vramTotalMib: Int
    let busy: Bool?
    let busyReason: String?
    let raw: String

    var isBusy: Bool { busy ?? false }

    enum CodingKeys: String, CodingKey {
        case timestampUtc = "timestamp_utc"
        case step
        case ollamaOk = "ollama_ok"
        case cloudflaredOk = "cloudflared_ok"
        case idleMin = "idle_min"
        case idleLimitMin = "idle_limit_min"
        case gpuPct = "gpu_pct"
        case vramUsedMib = "vram_used_mib"
        case vramTotalMib = "vram_total_mib"
        case busy
        case busyReason = "busy_reason"
        case raw
    }
}

struct LastStopInfo: Codable, Sendable {
    let reason: String
    let label: String
    let atLocal: String?

    enum CodingKeys: String, CodingKey {
        case reason, label
        case atLocal = "at_local"
    }
}

struct BootInfo: Codable, Sendable {
    let stage: Int
    let stageLabel: String
    let detail: String

    enum CodingKeys: String, CodingKey {
        case stage
        case stageLabel = "stage_label"
        case detail
    }
}

struct StatusSnapshot: Codable, Sendable {
    let state: InstanceState
    let error: String
    let checkedAt: Int
    let fastMode: Bool
    let service: ServiceInfo
    var config: RuntimeConfig?
    var gpuProfiles: [GpuProfile]?
    var catalog: [CatalogModel]?
    var colab: ColabInfo
    var accountPool: AccountPoolSnapshot?
    let publicAPI: PublicAPIInfo
    let heartbeat: HeartbeatInfo?
    let boot: BootInfo?
    let lastStop: LastStopInfo?
    var logs: [String]

    enum CodingKeys: String, CodingKey {
        case state, error
        case checkedAt = "checked_at"
        case fastMode = "fast_mode"
        case service, config
        case gpuProfiles = "gpu_profiles"
        case catalog
        case colab
        case accountPool = "account_pool"
        case publicAPI = "public_api"
        case heartbeat, boot
        case lastStop = "last_stop"
        case logs
    }
}

struct ProbeResult: Codable, Sendable {
    let reachable: Bool
    let httpCode: Int
    let latencyMs: Int
    let modelName: String?
    let parameterSize: String?
    let quantization: String?
    let contextLength: Int?
    let runner: String?
    let vramBytes: Int64?
    let error: String

    enum CodingKeys: String, CodingKey {
        case reachable
        case httpCode = "http_code"
        case latencyMs = "latency_ms"
        case modelName = "model_name"
        case parameterSize = "parameter_size"
        case quantization
        case contextLength = "context_length"
        case runner
        case vramBytes = "vram_bytes"
        case error
    }
}

struct ChatTestResult: Codable, Sendable {
    let ok: Bool
    let model: String?
    let httpCode: Int
    let latencyMs: Int
    let ttftMs: Int?
    let outputTokens: Int?
    let tokensPerSec: Double?
    let reply: String
    let reasoning: String?
    let error: String

    enum CodingKeys: String, CodingKey {
        case ok, model, reply, reasoning, error
        case httpCode = "http_code"
        case latencyMs = "latency_ms"
        case ttftMs = "ttft_ms"
        case outputTokens = "output_tokens"
        case tokensPerSec = "tokens_per_sec"
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case dashboard = "控制台"
    case studio = "模型显卡"
    case accounts = "账号池"
    case logs = "日志"
    case tools = "接入"
    var id: String { rawValue }
}

enum CatalogSourceMode: String, CaseIterable, Identifiable {
    case curated = "精选部署库"
    case ollamaOnline = "在线搜 Ollama"
    case hfOnline = "在线搜 HF GGUF"
    var id: String { rawValue }
}

struct OnlineModelItem: Codable, Sendable, Identifiable {
    let id: String
    let isOfficial: Bool?
    let description: String?
    let capabilities: [String]?
    let downloads: String?
    let likes: Int?
    let updated: String?

    enum CodingKeys: String, CodingKey {
        case id, description, capabilities, downloads, likes, updated
        case isOfficial = "is_official"
    }
}

struct OnlineSearchResponse: Codable, Sendable {
    let ok: Bool
    let source: String
    let query: String
    let results: [OnlineModelItem]
    let error: String?
}

struct OnlineModelTag: Codable, Sendable, Identifiable {
    var id: String { tag }
    let tag: String
    let shortTag: String
    let sizeGb: Double
    let sizeText: String
    let contextLength: Int
    let contextText: String
    let minGpu: String

    enum CodingKeys: String, CodingKey {
        case tag
        case shortTag = "short_tag"
        case sizeGb = "size_gb"
        case sizeText = "size_text"
        case contextLength = "context_length"
        case contextText = "context_text"
        case minGpu = "min_gpu"
    }
}

struct OnlineTagsResponse: Codable, Sendable {
    let ok: Bool
    let source: String
    let model: String
    let tags: [OnlineModelTag]
    let error: String?
}

enum LogFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case heartbeat = "心跳"
    case alerts = "事件"
    var id: String { rawValue }
}

enum MenuBarStyle: String, CaseIterable, Identifiable {
    case compact = "compact"
    case iconOnly = "iconOnly"

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .compact: return "图标 + 状态数值"
        case .iconOnly: return "仅显示图标"
        }
    }
}

enum QwenFormatters {
    static let fallbackGpuProfiles: [GpuProfile] = [
        GpuProfile(id: "H100", name: "H100 80GB", vramGb: 80, tier: "Ultra", cuHint: "~11-13 CU/h", supportsHighMem: true, desc: "80GB HBM3 · 70B 旗舰与超大上下文"),
        GpuProfile(id: "A100", name: "A100 40GB", vramGb: 40, tier: "Pro/Ultra", cuHint: "~7-8 CU/h", supportsHighMem: true, desc: "40GB HBM2e · 27B-32B 256K 主力"),
        GpuProfile(id: "G4", name: "G4 GPU", vramGb: 96, tier: "Pro/Ultra", cuHint: "按配额计费", supportsHighMem: false, desc: "新一代工作站卡 · 大显存高性价比"),
        GpuProfile(id: "L4", name: "L4 24GB", vramGb: 24, tier: "Pro/Ultra", cuHint: "~4.8 CU/h", supportsHighMem: false, desc: "24GB · 14B-30B MoE 均衡之选"),
        GpuProfile(id: "T4", name: "T4 16GB", vramGb: 16, tier: "Free/Pro/Ultra", cuHint: "~1.2-2 CU/h", supportsHighMem: true, desc: "16GB · 8B-14B 超省 CU 轻量卡"),
    ]

    static func shortModelName(_ full: String) -> String {
        let trimmed = full.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Qwen3.8" }
        let lastSeg = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        if lastSeg.hasSuffix(":latest") {
            return String(lastSeg.dropLast(":latest".count))
        }
        return lastSeg
    }

    static func modelsEqual(_ a: String, _ b: String) -> Bool {
        let norm: (String) -> String = { s in
            s.hasSuffix(":latest") ? String(s.dropLast(7)) : s
        }
        return a == b || norm(a) == norm(b)
    }

    static func gpuVramGb(_ gpu: String) -> Int {
        switch gpu.uppercased() {
        case "G4": return 96
        case "H100": return 80
        case "A100": return 40
        case "L4": return 24
        case "T4": return 16
        default: return 40
        }
    }

    static func uptimeText(_ seconds: Int) -> String {
        guard seconds > 0 else { return "未运行" }
        let mins = seconds / 60
        let hrs = mins / 60
        let remMins = mins % 60
        if hrs > 0 {
            return "\(hrs) 小时 \(remMins) 分"
        } else if mins > 0 {
            return "\(mins) 分钟"
        } else {
            return "\(seconds) 秒"
        }
    }

    static func vramText(usedMib: Int, totalMib: Int) -> String {
        let used = Double(usedMib) / 1024.0
        let total = Double(totalMib) / 1024.0
        return String(format: "%.1f / %.0f GB", used, total)
    }

    static func bytesText(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "--" }
        let gb = Double(bytes) / 1_073_741_824.0
        return String(format: "%.1f GB", gb)
    }

    private static let cuFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return f
    }()

    static func cuText(_ val: Double?) -> String {
        guard let val else { return "-- CU" }
        return (cuFormatter.string(from: NSNumber(value: val)) ?? String(format: "%.2f", val)) + " CU"
    }

    static func elapsedClock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s >= 3600 {
            return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static func sessionCostText(uptimeSeconds: Int, rate: Double?) -> String? {
        guard uptimeSeconds > 0, let r = rate, r > 0.01 else { return nil }
        let cost = Double(uptimeSeconds) / 3600.0 * r
        return String(format: "本次会话约耗 %.1f CU", cost)
    }

    private static let heartbeatRegex = try? NSRegularExpression(
        pattern: #"\[[0-9:]+Z\]\s+hb\s+(\d+/\d+)\s+ollama=(\w+)\s+cloudflared=(\w+)\s+idle=(\d+)m/(\d+)m\s+gpu=(\d+)%\s+vram=(\d+)\s*MiB/(\d+)\s*MiB(?:\s+active\(([^)]*)\))?"#
    )

    static func prettyLogBody(_ body: String) -> String {
        guard let re = heartbeatRegex,
              let m = re.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) else { return body }
        func g(_ i: Int) -> String {
            guard let r = Range(m.range(at: i), in: body) else { return "" }
            return String(body[r])
        }
        let mark: (String) -> String = { $0.lowercased() == "ok" ? "✓" : "✗" }
        var out = "hb \(g(1)) · Ollama\(mark(g(2))) 隧道\(mark(g(3))) · 闲置 \(g(4))/\(g(5))m · GPU \(g(6))%"
        out += activityTag(g(9))
        return out
    }

    static func activityTag(_ reason: String) -> String {
        if reason.hasPrefix("+") { return " · \(reason)请求" }
        if reason == "gpu" { return " · 推理中" }
        return ""
    }

    static func remainingHoursText(balance: Double?, rate: Double?) -> String {
        guard let b = balance, let r = rate, r > 0.01 else { return "当前未计费" }
        let hours = Int((b / r).rounded(.down))
        return String(format: "%.2f CU/h · 约剩 %d 小时", r, hours)
    }

    static func relativeTimeText(from date: Date?, now: Date = Date()) -> String {
        guard let date else { return "尚未同步" }
        let diff = max(0, Int(now.timeIntervalSince(date)))
        if diff < 5 { return "刚刚更新" }
        if diff < 60 { return "\(diff) 秒前" }
        let mins = diff / 60
        if mins < 60 { return "\(mins) 分钟前" }
        return "\(mins / 60) 小时前"
    }

    static func contextTag(_ len: Int?) -> String {
        let ctx = len ?? 262144
        if ctx >= 1024 {
            return "\(ctx / 1024)K"
        }
        return "\(ctx)"
    }
}
