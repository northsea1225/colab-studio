import SwiftUI

// MARK: - Root container

struct RootView: View {
    @ObservedObject var state: AppState
    @State private var confirmStop = false

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 10)

                Divider().opacity(0.5)

                Group {
                    switch state.selectedTab {
                    case .dashboard:
                        DashboardView(state: state, confirmStop: $confirmStop)
                    case .studio:
                        StudioView(state: state)
                    case .accounts:
                        AccountsView(state: state)
                    case .logs:
                        LogsView(state: state)
                    case .tools:
                        ToolsView(state: state)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let toast = state.toastMessage {
                ToastBanner(message: toast, isError: state.toastIsError)
                    .padding(.bottom, 16)
                    .padding(.horizontal, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: state.toastMessage)
        .frame(minWidth: 560, minHeight: 640)
        .alert("确认立即停止 Colab \(state.activeGpuLabel)？", isPresented: $confirmStop) {
            Button("取消", role: .cancel) {}
            Button("立即停止", role: .destructive) {
                Task { await state.stopInstance() }
            }
        } message: {
            Text(stopAlertMessage)
        }
    }

    private var stopAlertMessage: String {
        var msg = "将停止 \(state.vpsLabel) 上的 colab-qwen.service 并释放 Google Colab \(state.activeGpuLabel)，立刻停止消耗 CU。"
        if let snap = state.snapshot,
           let cost = QwenFormatters.sessionCostText(uptimeSeconds: state.liveUptime(at: Date()), rate: snap.colab.usageRate) {
            msg += "\n\n\(cost)。"
        }
        return msg
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            ConnectionChip(state: state.currentState, vpsLabel: state.vpsLabel)
                .fixedSize()

            Spacer(minLength: 6)

            Picker("", selection: $state.selectedTab) {
                ForEach(AppTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 380)

            Spacer(minLength: 6)

            Button {
                Task {
                    switch state.selectedTab {
                    case .logs:
                        await state.refreshLogs()
                    case .accounts:
                        await state.refreshAccounts()
                    default:
                        await state.refresh(fast: false, force: true)
                    }
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .semibold))
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .animation(
                        spinning ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default,
                        value: spinning
                    )
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.06), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("刷新 (⌘R)")
            .disabled(spinning)
        }
    }

    private var spinning: Bool {
        switch state.selectedTab {
        case .logs: return state.isLogsLoading
        case .accounts: return state.isAccountsLoading
        default: return state.isLoading
        }
    }
}

// MARK: - Dashboard tab

struct DashboardView: View {
    @ObservedObject var state: AppState
    @Binding var confirmStop: Bool

    private var snap: StatusSnapshot? { state.snapshot }
    private var curState: InstanceState { state.currentState }
    private var isBusy: Bool { curState == .running && (snap?.heartbeat?.isBusy ?? false) }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                heroCard
                quickConfigStrip
                telemetryGrid
                healthStrip
                latestActivityCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 20)
        }
    }

    // MARK: Hero

    private var accentColor: Color {
        switch curState {
        case .running: return isBusy ? .orange : .green
        case .starting: return .orange
        case .stopped: return .gray
        case .error: return .red
        case .loading: return .indigo
        }
    }

    private var statusTitle: String {
        switch curState {
        case .running: return isBusy ? "运行中 · 正在推理" : "运行中 · 已就绪"
        case .starting: return "正在启动 \(state.configuredGpu)"
        case .stopped: return "已停止 · 不消耗 CU"
        case .error: return "无法连接控制节点"
        case .loading: return "正在读取状态…"
        }
    }

    private var statusSubtitle: String {
        if let msg = state.modelActionLabel { return msg }
        if let msg = state.actionLabel { return msg }
        switch curState {
        case .running:
            return "\(state.activeModelName) · \(state.activeGpuLabel) 公网 API 可用"
        case .starting:
            return snap?.boot?.stageLabel ?? "正在申请 Colab \(state.configuredGpu) 并部署 \(state.configuredModelShortName)"
        case .stopped:
            let cfgSummary = "预设：\(state.configuredGpu)\(state.runtimeConfig.highMem ? " High-RAM" : "") · \(state.configuredModelShortName)"
            if let stop = snap?.lastStop {
                let when = stop.atLocal.map { "\($0) " } ?? ""
                return "上次 \(when)\(stop.label) · \(cfgSummary)"
            }
            return "Colab 实例已释放 · \(cfgSummary)"
        case .error:
            let err = snap?.error ?? ""
            return err.isEmpty ? "请检查网络或 SSH 密钥" : err
        case .loading:
            return "正在同步 \(state.vpsLabel) 与公网端点"
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 10) {
                StatusBeacon(color: accentColor, pulse: curState != .stopped && curState != .error)
                Text(statusTitle)
                    .font(.system(size: 17, weight: .bold))
                Spacer(minLength: 6)
                if isBusy, let hb = snap?.heartbeat {
                    BusyBadge(text: (hb.busyReason ?? "").hasPrefix("+") ? "\(hb.busyReason ?? "")请求" : "GPU \(hb.gpuPct)%")
                }
            }

            Text(statusSubtitle)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 5) {
                TagPill(text: state.activeGpuLabel, tint: .cyan)
                TagPill(text: snap?.publicAPI.parameterSize ?? "--", tint: .indigo)
                TagPill(text: snap?.publicAPI.quantization ?? "--", tint: .purple)
                TagPill(text: QwenFormatters.contextTag(snap?.publicAPI.contextLength ?? state.runtimeConfig.contextLength) + " ctx", tint: .teal)
                if let email = snap?.colab.accountEmail ?? state.activeAccountSummary?.email {
                    let shortAcc = snap?.colab.accountLabel ?? email.split(separator: "@").first.map(String.init) ?? email
                    let tier = snap?.colab.tierHint ?? state.activeAccountSummary?.tierHint
                    Button {
                        state.selectedTab = .accounts
                    } label: {
                        TagPill(text: tier != nil ? "\(shortAcc) · \(tier!)" : shortAcc, tint: .amber)
                    }
                    .buttonStyle(.plain)
                    .help("点击管理多账号池（当前：\(email)）")
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: (curState == .running || curState == .starting) ? 1 : 30)) { ctx in
                    Text(QwenFormatters.relativeTimeText(from: state.lastUpdated, now: ctx.date))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }

            if curState == .starting {
                BootProgressView(
                    gpuLabel: state.configuredGpu,
                    boot: snap?.boot ?? BootInfo(stage: 1, stageLabel: "申请 \(state.configuredGpu) 节点", detail: ""),
                    elapsed: { state.liveUptime(at: $0) }
                )
            }

            if state.isModelActionInFlight {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(state.modelActionLabel ?? "正在处理模型任务…")
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                        Spacer()
                        Button("取消") {
                            state.cancelModelAction()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    if let p = state.pullProgress {
                        ProgressBar(value: p, tint: .orange)
                    }
                    if let detail = state.pullDetailText, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(9)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            actionRow
                .padding(.top, 2)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [accentColor.opacity(0.16), accentColor.opacity(0.03)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(accentColor.opacity(0.28), lineWidth: 1)
        )
        .animation(.easeInOut(duration: 0.25), value: curState)
    }

    private var quickConfigStrip: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(state.gpuProfiles) { gpu in
                    Button {
                        Task { _ = await state.saveConfig(gpu: gpu.id, highMem: gpu.supportsHighMem ? state.runtimeConfig.highMem : false) }
                    } label: {
                        HStack {
                            Text("\(gpu.name) (\(gpu.cuHint))")
                            if gpu.id == state.configuredGpu {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "cpu")
                        .font(.system(size: 11))
                    Text("显卡: \(state.configuredGpu)\(state.runtimeConfig.highMem ? "+HM" : "")")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(curState == .starting || state.isConfigSaving)
            .help(curState == .running ? "修改后将在下次启动时生效" : "选择下次启动申请的 Colab GPU")

            Menu {
                if curState == .running && !state.installedModels.isEmpty {
                    Section("磁盘已缓存（秒切）") {
                        ForEach(state.installedModels) { m in
                            Button {
                                Task { _ = await state.loadModel(m.name) }
                            } label: {
                                HStack {
                                    Text("\(m.name) (\(QwenFormatters.bytesText(m.vramBytes)))")
                                    if QwenFormatters.modelsEqual(m.name, state.activeModelName) {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }

                let pinned = state.catalogModels.filter { state.isPinned($0.id) }
                if !pinned.isEmpty {
                    Section("⭐ 常用收藏") {
                        ForEach(pinned) { item in
                            quickModelButton(for: item)
                        }
                    }
                }

                let cats = orderedCatalogCategories
                if !cats.isEmpty {
                    Section("按分类浏览（\(state.catalogModels.count) 款）") {
                        ForEach(cats, id: \.self) { cat in
                            let items = state.catalogModels.filter { $0.category == cat }
                            Menu("\(cat)（\(items.count)）") {
                                ForEach(items) { item in
                                    quickModelButton(for: item)
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "cube.box")
                        .font(.system(size: 11))
                    Text(curState == .running ? "热切: \(QwenFormatters.shortModelName(state.activeModelName))" : "模型: \(state.configuredModelShortName)")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(curState == .starting || state.isConfigSaving || state.isModelActionInFlight)
            .help(curState == .running ? "当前运行中，选择模型将免换卡直接热拉取并切换" : "选择启动时自动部署的模型")

            Spacer()

            Button {
                state.selectedTab = .studio
            } label: {
                HStack(spacing: 4) {
                    Text("模型与显卡")
                        .font(.system(size: 11.5, weight: .medium))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(.indigo)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
        )
    }

    private var orderedCatalogCategories: [String] {
        var cats: [String] = []
        for item in state.catalogModels where !cats.contains(item.category) {
            cats.append(item.category)
        }
        return cats
    }

    @ViewBuilder
    private func quickModelButton(for item: CatalogModel) -> some View {
        let gpuVram = Double(QwenFormatters.gpuVramGb(state.activeGpuLabel))
        let fitWarn = (item.sizeGb + 2.0 > gpuVram) ? " ⚠" : ""
        Button {
            Task {
                if curState == .running {
                    await state.pullAndLoadModel(item.id, recommendedCtx: item.recommendedCtx)
                } else {
                    _ = await state.saveConfig(model: item.id, ctx: min(262144, max(4096, item.recommendedCtx)))
                }
            }
        } label: {
            HStack {
                Text("\(item.label) (\(String(format: "%.0fG", item.sizeGb))\(fitWarn))")
                if QwenFormatters.modelsEqual(item.id, state.activeModelName) {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    @ViewBuilder
    private var actionRow: some View {
        HStack(spacing: 8) {
            switch curState {
            case .stopped, .error, .loading:
                Button {
                    Task { await state.startInstance() }
                } label: {
                    Label(state.isActionInFlight ? "正在下发…" : "启动 \(state.configuredGpu)", systemImage: "play.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(minWidth: 112)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .disabled(state.isActionInFlight || curState == .loading)

                Button {
                    Task { await state.refresh(fast: false) }
                } label: {
                    Label("刷新状态", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(state.isLoading)

            case .starting:
                Button {
                    confirmStop = true
                } label: {
                    Label("取消启动", systemImage: "xmark.circle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(state.isActionInFlight)

                Button {
                    state.selectedTab = .logs
                } label: {
                    Label("查看启动日志", systemImage: "text.alignleft")
                }
                .buttonStyle(.bordered)

            case .running:
                Button {
                    confirmStop = true
                } label: {
                    Label(state.isActionInFlight ? "正在停止…" : "停止省 CU", systemImage: "stop.circle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(state.isActionInFlight)

                Button {
                    state.copyToClipboard(state.openaiEndpoint, label: " API 地址")
                } label: {
                    Label("复制 API", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)

                Button {
                    Task { await state.runProbe() }
                } label: {
                    Label(state.isProbing ? "探活中…" : "探活", systemImage: "waveform.path.ecg")
                }
                .buttonStyle(.bordered)
                .disabled(state.isProbing)
                .help("只读请求 /api/ps，不会重置闲置计时")
            }
            Spacer(minLength: 0)
        }
        .controlSize(.large)
    }

    // MARK: Telemetry

    private var telemetryGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            cuCard
            vramCard
            idleCard
            endpointCard
        }
    }

    private var cuCard: some View {
        let bal = snap?.colab.cuBalance
        let rate = snap?.colab.usageRate
        let active = (snap?.colab.activeAssignments ?? 0) > 0
        let poolCount = state.accountPool?.accounts.count ?? 0
        let poolTotal = state.accountPool?.totalCu
        return MetricCard(title: "Colab CU 余额", icon: "bolt.circle.fill", iconColor: .amber) {
            BigValue(QwenFormatters.cuText(bal))
            Text(active ? QwenFormatters.remainingHoursText(balance: bal, rate: rate) : "0 个活跃节点 · 未计费")
                .metricCaption()
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                let cost = QwenFormatters.sessionCostText(uptimeSeconds: state.liveUptime(at: ctx.date), rate: rate)
                let poolText = (poolCount > 1 && poolTotal != nil) ? "账号池总计 \(QwenFormatters.cuText(poolTotal))" : nil
                Text(cost ?? poolText ?? "停机期间不扣费")
                    .metricCaption(tertiary: true)
            }
        }
    }

    private var vramCard: some View {
        let hb = snap?.heartbeat
        let used = hb?.vramUsedMib ?? 0
        let total = hb?.vramTotalMib ?? (QwenFormatters.gpuVramGb(state.activeGpuLabel) * 1024)
        let live = curState == .running && hb != nil
        let ratio = live && total > 0 ? min(1.0, Double(used) / Double(total)) : 0.0
        let primary: String = {
            if live { return QwenFormatters.vramText(usedMib: used, totalMib: total) }
            if curState == .starting { return "加载中…" }
            return "未分配"
        }()
        let caption: String = {
            if live, let hb { return "GPU 利用率 \(hb.gpuPct)%" + (hb.isBusy ? " · 活跃" : " · 空闲") }
            return "\(state.configuredGpu) · 预设 \(QwenFormatters.gpuVramGb(state.configuredGpu)) GB"
        }()
        return MetricCard(title: "\(state.activeGpuLabel) 显存与负载", icon: "cpu.fill", iconColor: .purple) {
            BigValue(primary)
            ProgressBar(value: ratio, tint: .purple)
            Text(caption).metricCaption()
        }
    }

    private var idleCard: some View {
        let limit = snap?.heartbeat?.idleLimitMin ?? state.runtimeConfig.idleStopMinutes
        let idle = snap?.heartbeat?.idleMin ?? 0
        let remain = max(0, limit - idle)
        let live = curState == .running && snap?.heartbeat != nil && limit > 0
        let ratio = live ? Double(remain) / Double(limit) : 0.0
        let tint: Color = remain <= 10 ? .orange : .teal
        return MetricCard(title: "闲置自动停机", icon: "timer", iconColor: live ? tint : .secondary) {
            BigValue(limit == 0 ? "已关闭" : (live ? "剩 \(remain) 分钟" : "\(limit) 分钟"))
            ProgressBar(value: limit == 0 ? 0 : ratio, tint: tint)
            Text(limit == 0 ? "需手动停机释放资源" : (live ? (isBusy ? "有新请求 · 计时已重置" : "已闲置 \(idle) / \(limit) 分钟") : "无推理请求满 \(limit) 分钟即停机"))
                .metricCaption()
        }
    }

    private var endpointCard: some View {
        let api = snap?.publicAPI
        let reachable = api?.reachable ?? false
        let probeWarn = (curState == .running && !reachable)
        let primary: String = {
            if curState == .error { return "连接异常" }
            if reachable, let ms = api?.latencyMs { return "\(ms) ms" }
            if probeWarn { return "探活超时" }
            if curState == .starting { return "等待隧道" }
            return "离线"
        }()
        let caption: String = {
            if reachable { return "HTTP 200 · \(state.endpointHost)" }
            if probeWarn { return "HTTP \(api?.httpCode ?? 0) · 心跳正常" }
            return state.endpointHost
        }()
        let iconColor: Color = reachable ? .green : (probeWarn ? .orange : .secondary)
        return MetricCard(title: "公网端点", icon: "network", iconColor: iconColor) {
            BigValue(primary)
            Text(caption)
                .metricCaption()
            if (snap?.service.uptimeSeconds ?? 0) > 0 {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let up = state.liveUptime(at: ctx.date)
                    Text("已运行 \(QwenFormatters.elapsedClock(up))")
                        .metricCaption(tertiary: true)
                        .monospacedDigit()
                }
            } else {
                Text("服务未运行")
                    .metricCaption(tertiary: true)
            }
        }
    }

    // MARK: Health strip & activity

    private var healthStrip: some View {
        let hb = snap?.heartbeat
        let running = curState == .running
        let svcActive = snap?.service.active == "active"
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                HealthPill(title: "Ollama", ok: running && svcActive && (hb?.ollamaOk ?? true))
                HealthPill(title: "SSE 防断流", ok: running && svcActive && (hb?.ollamaOk ?? true))
                HealthPill(title: "Cloudflared", ok: running && svcActive && (hb?.cloudflaredOk ?? true))
                HealthPill(title: "公网 API", ok: snap?.publicAPI.reachable ?? false)
                TagPill(text: "并发 \(snap?.service.numParallel ?? state.runtimeConfig.numParallel)", tint: .secondary)
                if let hw = snap?.colab.hardware {
                    TagPill(text: "\(hw) · \(snap?.colab.shape ?? "Standard")", tint: .secondary)
                }
                if let runner = snap?.publicAPI.runner {
                    TagPill(text: runner, tint: .secondary)
                }
            }
        }
    }

    private var latestActivityCard: some View {
        let latest = snap?.logs.last.map { QwenFormatters.prettyLogBody(Self.stripJournalPrefix($0)) } ?? "暂无日志"
        return Button {
            state.selectedTab = .logs
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "text.alignleft")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("最近一条记录")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(latest)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func stripJournalPrefix(_ line: String) -> String {
        if let r = line.range(of: #"^\S+\s+\S+\s+[^:]+:\s"#, options: .regularExpression) {
            return String(line[r.upperBound...])
        }
        return line
    }
}

// MARK: - Boot progress

private struct BootProgressView: View {
    let gpuLabel: String
    let boot: BootInfo
    let elapsed: (Date) -> Int
    private var steps: [String] {
        ["申请 \(gpuLabel)", "拉取模型", "加载显存", "建立隧道", "端点就绪"]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(Array(steps.enumerated()), id: \.offset) { idx, title in
                    let n = idx + 1
                    let done = n < boot.stage
                    let current = n == boot.stage
                    VStack(spacing: 5) {
                        Capsule()
                            .fill(done ? Color.green : (current ? Color.orange : Color.primary.opacity(0.1)))
                            .frame(height: 4)
                        HStack(spacing: 3) {
                            if done {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.green)
                            }
                            Text(title)
                                .font(.system(size: 10, weight: current ? .semibold : .regular))
                                .foregroundStyle(current ? .primary : (done ? .secondary : .tertiary))
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(boot.detail.isEmpty ? boot.stageLabel : DashboardView.stripJournalPrefix(boot.detail))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text("已用 \(QwenFormatters.elapsedClock(elapsed(ctx.date)))")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text("首次拉取新模型可能需要数分钟，完成后会弹出系统通知，可先关闭窗口。")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Reusable components

struct MetricCard<Content: View>: View {
    let title: String
    let icon: String
    let iconColor: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            content()
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 112, maxHeight: 112, alignment: .topLeading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }
}

private struct BigValue: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 19, weight: .bold, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .contentTransition(.numericText())
    }
}

private extension Text {
    func metricCaption(tertiary: Bool = false) -> some View {
        self.font(.system(size: 11))
            .foregroundStyle(tertiary ? .tertiary : .secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }
}

struct ProgressBar: View {
    let value: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.09))
                Capsule()
                    .fill(tint)
                    .frame(width: max(0, min(geo.size.width, geo.size.width * value)))
                    .animation(.easeInOut(duration: 0.35), value: value)
            }
        }
        .frame(height: 5)
    }
}

struct HealthPill: View {
    let title: String
    let ok: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(ok ? Color.green : Color.secondary.opacity(0.45))
                .frame(width: 6.5, height: 6.5)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ok ? .primary : .secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.055), in: Capsule())
    }
}

struct TagPill: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(tint == .secondary ? Color.secondary : tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background((tint == .secondary ? Color.primary : tint).opacity(0.1), in: Capsule())
    }
}

private struct BusyBadge: View {
    let text: String
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "waveform")
                .font(.system(size: 10, weight: .bold))
                .opacity(pulse ? 1 : 0.45)
            Text(text)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.orange.opacity(0.14), in: Capsule())
        .onAppear {
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

private struct ConnectionChip: View {
    let state: InstanceState
    let vpsLabel: String

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(vpsLabel)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .help(state == .error ? "控制节点连接失败" : "控制节点 \(vpsLabel)")
    }

    private var color: Color {
        switch state {
        case .error: return .red
        case .loading: return .gray
        default: return .green
        }
    }
}

struct StatusBeacon: View {
    let color: Color
    let pulse: Bool
    @State private var animate = false

    var body: some View {
        ZStack {
            if pulse {
                Circle()
                    .fill(color.opacity(0.35))
                    .frame(width: 20, height: 20)
                    .scaleEffect(animate ? 1.35 : 0.7)
                    .opacity(animate ? 0.0 : 0.75)
            }
            Circle()
                .fill(color)
                .frame(width: 10, height: 10)
                .shadow(color: color.opacity(0.55), radius: 3)
        }
        .frame(width: 20, height: 20)
        .onAppear {
            withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) { animate = true }
        }
    }
}

struct ToastBanner: View {
    let message: String
    let isError: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.orange : Color.green)
                .font(.system(size: 12.5))
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThickMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }
}

extension Color {
    static let amber = Color(red: 0.95, green: 0.68, blue: 0.15)
}
