import SwiftUI

struct StudioView: View {
    @ObservedObject var state: AppState

    @State private var draftGpu: String = "A100"
    @State private var draftHighMem: Bool = false
    @State private var draftCtx: Int = 262144
    @State private var draftParallel: Int = 1
    @State private var draftIdle: Int = 45
    @State private var didSeedDraft: Bool = false

    @State private var showAddModelSheet: Bool = false
    @State private var confirmRestartApply: Bool = false
    @State private var customQuickModel: String = ""

    private var savedCfg: RuntimeConfig { state.runtimeConfig }
    private var isLive: Bool { state.currentState == .running }

    private var hasUnsavedChanges: Bool {
        draftGpu != savedCfg.gpuType
            || draftHighMem != savedCfg.highMem
            || draftCtx != savedCfg.contextLength
            || draftParallel != savedCfg.numParallel
            || draftIdle != savedCfg.idleStopMinutes
    }

    private var requiresRestartChange: Bool {
        draftGpu != savedCfg.gpuType
            || draftHighMem != savedCfg.highMem
            || draftCtx != savedCfg.contextLength
            || draftParallel != savedCfg.numParallel
    }

    private var categories: [String] {
        var cats = ["全部"]
        if !state.pinnedModelIds.isEmpty {
            cats.append("⭐ 收藏")
        }
        for m in state.catalogModels {
            if !cats.contains(m.category) {
                cats.append(m.category)
            }
        }
        return cats
    }

    private func categoryCount(_ cat: String) -> Int {
        if cat == "全部" { return state.catalogModels.count }
        if cat == "⭐ 收藏" { return state.catalogModels.filter { state.isPinned($0.id) }.count }
        return state.catalogModels.filter { $0.category == cat }.count
    }

    private var filteredCatalog: [CatalogModel] {
        let gpuVram = Double(QwenFormatters.gpuVramGb(draftGpu))
        let q = state.studioSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let selectedCat = state.studioSelectedCategory
        let filtered = state.catalogModels.filter { item in
            let catOk: Bool
            if selectedCat == "全部" {
                catOk = true
            } else if selectedCat == "⭐ 收藏" {
                catOk = state.isPinned(item.id)
            } else {
                catOk = (item.category == selectedCat)
            }
            let fitOk = !state.studioOnlyFitGpu || (gpuVram >= item.sizeGb + 2.0)
            let searchOk = q.isEmpty
                || item.label.lowercased().contains(q)
                || item.id.lowercased().contains(q)
                || item.notes.lowercased().contains(q)
                || item.category.lowercased().contains(q)
            return catOk && fitOk && searchOk
        }
        if selectedCat == "全部" && !state.pinnedModelIds.isEmpty {
            let pinned = filtered.filter { state.isPinned($0.id) }
            let rest = filtered.filter { !state.isPinned($0.id) }
            return pinned + rest
        }
        return filtered
    }

    private var currentOnlineResults: [OnlineModelItem] {
        state.studioCatalogSource == .hfOnline ? state.onlineHfResults : state.onlineOllamaResults
    }

    private var onlineQuickChips: [(label: String, query: String)] {
        if state.studioCatalogSource == .hfOnline {
            return [
                ("热门 GGUF", ""),
                ("unsloth", "unsloth"),
                ("bartowski", "bartowski"),
                ("Qwen3.8", "Qwen3.8"),
                ("Gemma-4", "gemma-4"),
                ("abliterated", "abliterated"),
                ("DeepSeek", "deepseek"),
                ("Coder", "coder"),
            ]
        }
        return [
            ("热门", ""),
            ("Qwen", "qwen"),
            ("Gemma", "gemma"),
            ("无审查", "abliterated"),
            ("DeepSeek", "deepseek"),
            ("代码", "coder"),
            ("视觉", "vision"),
            ("GLM", "glm"),
            ("Llama", "llama"),
            ("Mistral", "mistral"),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                gpuAndParamsCard
                if isLive {
                    liveModelsCard
                }
                catalogCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .onAppear { syncDraftFromState(force: !didSeedDraft) }
        .onChange(of: state.snapshot?.config) { _, newCfg in
            if let newCfg {
                applyDraft(newCfg)
            }
        }
        .sheet(isPresented: $showAddModelSheet) {
            AddCustomModelSheet(state: state, defaultGpu: draftGpu)
        }
        .alert("确认立即重启以切换至 \(draftGpu)？", isPresented: $confirmRestartApply) {
            Button("取消", role: .cancel) {}
            Button("保存并重启实例", role: .destructive) {
                Task {
                    await state.saveAndRestartWithConfig(
                        gpu: draftGpu,
                        highMem: draftHighMem,
                        ctx: draftCtx,
                        parallel: draftParallel,
                        idle: draftIdle
                    )
                }
            }
        } message: {
            Text("将保存配置并停止当前 Colab 会话，然后重新申请 \(draftGpu)\(draftHighMem ? " High-RAM" : "")（上下文 \(draftCtx / 1024)K）并自动跳回控制台展示启动进度。")
        }
    }

    private func syncDraftFromState(force: Bool) {
        if force {
            applyDraft(savedCfg)
            didSeedDraft = true
        }
    }

    private func applyDraft(_ cfg: RuntimeConfig) {
        draftGpu = cfg.gpuType
        draftHighMem = cfg.highMem
        draftCtx = cfg.contextLength
        draftParallel = cfg.numParallel
        draftIdle = cfg.idleStopMinutes
    }

    // MARK: - Section 1: GPU & Runtime Config

    private var gpuAndParamsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "cpu.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.indigo)
                    Text("显卡与运行规格")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                Spacer()
                if hasUnsavedChanges {
                    TagPill(text: "有未保存修改", tint: .orange)
                } else {
                    TagPill(text: "当前：\(savedCfg.gpuType)\(savedCfg.highMem ? "+HM" : "")", tint: .indigo)
                }
            }

            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible(), spacing: 8)
            ], spacing: 8) {
                ForEach(state.gpuProfiles) { gpu in
                    GpuChoiceCard(
                        profile: gpu,
                        isSelected: draftGpu == gpu.id,
                        eligibility: gpuEligibility(gpu.id),
                        onSelect: {
                            draftGpu = gpu.id
                            if !gpu.supportsHighMem {
                                draftHighMem = false
                            }
                        }
                    )
                }
            }

            Divider().opacity(0.4)

            VStack(spacing: 9) {
                HStack(spacing: 12) {
                    let curProfile = state.gpuProfiles.first { $0.id == draftGpu }
                    Toggle("高内存规格 (--high-mem)", isOn: $draftHighMem)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12))
                        .disabled(!(curProfile?.supportsHighMem ?? false))

                    Spacer()

                    HStack(spacing: 6) {
                        Text("上下文")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $draftCtx) {
                            Text("32K").tag(32768)
                            Text("64K").tag(65536)
                            Text("128K").tag(131072)
                            Text("256K").tag(262144)
                            if ![32768, 65536, 131072, 262144].contains(draftCtx) {
                                Text("\(draftCtx / 1024)K").tag(draftCtx)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 82)
                    }
                }

                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Text("并发")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $draftParallel) {
                            Text("1（单槽稳妥）").tag(1)
                            Text("2").tag(2)
                            Text("4").tag(4)
                        }
                        .labelsHidden()
                        .frame(width: 118)
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        Text("闲置停机")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $draftIdle) {
                            Text("15 分钟").tag(15)
                            Text("30 分钟").tag(30)
                            Text("45 分钟").tag(45)
                            Text("60 分钟").tag(60)
                            Text("90 分钟").tag(90)
                            Text("关闭").tag(0)
                        }
                        .labelsHidden()
                        .frame(width: 96)
                    }
                }
            }

            if isLive && (draftGpu != savedCfg.gpuType || draftHighMem != savedCfg.highMem || draftCtx != savedCfg.contextLength || draftParallel != savedCfg.numParallel) {
                Text("当前已有实例运行：保存后，显卡/高内存/上下文/并发参数将在下次启动时生效（切换模型可直接下方热加载）。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
            }

            HStack {
                if hasUnsavedChanges {
                    Button("还原") {
                        applyDraft(savedCfg)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
                if isLive && requiresRestartChange {
                    Button {
                        confirmRestartApply = true
                    } label: {
                        Label("保存并换卡重启", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(state.isConfigSaving || state.isActionInFlight || state.isModelActionInFlight)
                }
                Button {
                    Task {
                        _ = await state.saveConfig(
                            gpu: draftGpu,
                            highMem: draftHighMem,
                            ctx: draftCtx,
                            parallel: draftParallel,
                            idle: draftIdle
                        )
                    }
                } label: {
                    Label(state.isConfigSaving ? "正在保存…" : "保存配置", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.small)
                .disabled(!hasUnsavedChanges || state.isConfigSaving)
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    private enum GpuEligibility {
        case activeOk
        case failoverOk(String)
        case unavailable
        case unknown
    }

    private func gpuEligibility(_ gpuId: String) -> GpuEligibility {
        guard let pool = state.accountPool else { return .unknown }
        if let active = state.activeAccountSummary, active.cuFetched {
            if active.eligibleGpus.contains(gpuId) && (active.cuBalance ?? 100) >= (active.minCu ?? pool.minCu) {
                return .activeOk
            }
        }
        if let backup = pool.accounts.first(where: { $0.enabled && $0.cuFetched && $0.eligibleGpus.contains(gpuId) && ($0.cuBalance ?? 0) >= ($0.minCu ?? pool.minCu) }) {
            return .failoverOk(backup.label)
        }
        if pool.accounts.contains(where: { $0.cuFetched }) {
            return .unavailable
        }
        return .unknown
    }

    // MARK: - Section 2: Live VM Hot Model Management

    private var liveModelsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.orange)
                    Text("运行中热管理（免换卡热切模型）")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                Spacer()
                Button {
                    Task { await state.syncMagpie() }
                } label: {
                    Label(state.isSyncingMagpie ? "同步中…" : "同步到 Magpie", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.isSyncingMagpie)
                .help("刷新本地 Magpie 与 Codex 模型目录")
            }

            if state.isModelActionInFlight, let msg = state.modelActionLabel {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(msg)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.orange)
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
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            // Loaded in VRAM
            VStack(alignment: .leading, spacing: 6) {
                Text("显存常驻（当前服务中）")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                if state.loadedModels.isEmpty {
                    Text("当前显存空闲（可在下方点击「加载到显存」或直接发起 API 请求激活）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                } else {
                    ForEach(state.loadedModels) { m in
                        HStack(spacing: 8) {
                            Circle().fill(Color.green).frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(m.name)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                                Text("显存 \(QwenFormatters.bytesText(m.vramBytes)) · 上下文 \(QwenFormatters.contextTag(m.contextLength)) · \(m.runner ?? "llamacpp")")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("卸载显存") {
                                Task { await state.unloadModel(m.name) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(state.isModelActionInFlight)
                        }
                        .padding(8)
                        .background(Color.green.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
            }

            // Installed on VM disk
            if !state.installedModels.isEmpty {
                let totalDiskBytes: Int64 = state.installedModels.reduce(0) { $0 + ($1.vramBytes ?? 0) }
                Divider().opacity(0.35)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Colab 磁盘已缓存模型（\(state.installedModels.count) 个 · 共 \(QwenFormatters.bytesText(totalDiskBytes))）")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    ForEach(state.installedModels) { m in
                        let isLoaded = state.loadedModels.contains { QwenFormatters.modelsEqual($0.name, m.name) }
                        HStack(spacing: 8) {
                            Text(m.name)
                                .font(.system(size: 11.5, design: .monospaced))
                                .lineLimit(1)
                            TagPill(text: m.parameterSize ?? "--", tint: .secondary)
                            TagPill(text: QwenFormatters.bytesText(m.vramBytes), tint: .secondary)
                            Spacer()
                            if isLoaded {
                                TagPill(text: "已加载", tint: .green)
                            } else {
                                Button("加载到显存") {
                                    Task { _ = await state.loadModel(m.name) }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.indigo)
                                .controlSize(.small)
                                .disabled(state.isModelActionInFlight)

                                Button(role: .destructive) {
                                    Task { await state.deleteInstalledModel(m.name) }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(state.isModelActionInFlight)
                                .help("从 Colab VM 磁盘删除以腾出空间")
                            }
                        }
                    }
                }
            }

            // Quick arbitrary Ollama / hf.co tag pull
            Divider().opacity(0.35)
            HStack(spacing: 8) {
                TextField("直接热拉取任意模型（如 hf.co/bartowski/... 或 qwen3:32b）", text: $customQuickModel)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
                Button("拉取并切换") {
                    let target = customQuickModel.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !target.isEmpty else { return }
                    Task {
                        await state.pullAndLoadModel(target)
                        customQuickModel = ""
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
                .disabled(customQuickModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.isModelActionInFlight)
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.22), lineWidth: 0.75)
        )
    }

    // MARK: - Section 3: Curated + Online Model Market

    private var catalogCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.indigo)
                    Text("模型部署库（\(state.catalogModels.count) 款）")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                Spacer()
                Button {
                    showAddModelSheet = true
                } label: {
                    Label("手动添加", systemImage: "plus")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.small)
            }

            Picker("", selection: $state.studioCatalogSource) {
                ForEach(CatalogSourceMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if state.studioCatalogSource == .curated {
                curatedCatalogBody
            } else {
                onlineCatalogBody
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
        .task(id: state.studioCatalogSource) {
            if state.studioCatalogSource == .ollamaOnline && state.onlineOllamaResults.isEmpty {
                await state.searchOnlineModels(source: .ollamaOnline, query: state.studioOnlineQuery)
            } else if state.studioCatalogSource == .hfOnline && state.onlineHfResults.isEmpty {
                await state.searchOnlineModels(source: .hfOnline, query: state.studioOnlineQuery)
            }
        }
    }

    @ViewBuilder
    private var curatedCatalogBody: some View {
        HStack(spacing: 8) {
            TextField("搜索模型名称、标签、类别或说明…", text: $state.studioSearchText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))

            Button {
                state.studioOnlyFitGpu.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: state.studioOnlyFitGpu ? "checkmark.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11))
                    Text("仅看适配 \(draftGpu)")
                        .font(.system(size: 11, weight: state.studioOnlyFitGpu ? .semibold : .regular))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    state.studioOnlyFitGpu ? Color.green.opacity(0.18) : Color.primary.opacity(0.06),
                    in: Capsule()
                )
                .foregroundStyle(state.studioOnlyFitGpu ? .green : .secondary)
            }
            .buttonStyle(.plain)
            .help("仅显示当前所选显卡 \(draftGpu)（\(QwenFormatters.gpuVramGb(draftGpu))GB）可完整装入显存的模型")
        }

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(categories, id: \.self) { cat in
                    Button {
                        state.studioSelectedCategory = cat
                    } label: {
                        Text("\(cat) (\(categoryCount(cat)))")
                            .font(.system(size: 11, weight: state.studioSelectedCategory == cat ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                state.studioSelectedCategory == cat ? Color.indigo.opacity(0.2) : Color.primary.opacity(0.06),
                                in: Capsule()
                            )
                            .foregroundStyle(state.studioSelectedCategory == cat ? .indigo : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if filteredCatalog.isEmpty {
            Text("暂无匹配模型，可切换分类/取消显存过滤，或切换到「在线搜 Ollama / HF GGUF」实时搜索加入。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
        } else {
            LazyVStack(spacing: 8) {
                ForEach(filteredCatalog) { item in
                    CatalogModelRow(
                        item: item,
                        selectedGpu: draftGpu,
                        isPinned: state.isPinned(item.id),
                        isConfiguredDefault: QwenFormatters.modelsEqual(item.id, savedCfg.modelName),
                        isLoaded: state.loadedModels.contains { QwenFormatters.modelsEqual($0.name, item.id) },
                        isInstalled: state.installedModels.contains { QwenFormatters.modelsEqual($0.name, item.id) },
                        isLive: isLive,
                        isBusy: state.isModelActionInFlight || state.isConfigSaving,
                        onTogglePin: {
                            state.togglePin(item.id)
                        },
                        onSelectDefault: { applyCtx in
                            Task {
                                _ = await state.saveConfig(
                                    model: item.id,
                                    ctx: applyCtx ? min(262144, max(4096, item.recommendedCtx)) : nil
                                )
                            }
                        },
                        onHotDeploy: {
                            Task { await state.pullAndLoadModel(item.id, recommendedCtx: item.recommendedCtx) }
                        },
                        onRemoveCustom: {
                            Task { await state.removeCatalogModel(id: item.id) }
                        }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var onlineCatalogBody: some View {
        HStack(spacing: 8) {
            TextField(
                state.studioCatalogSource == .hfOnline ? "搜索 HuggingFace GGUF 仓库（如 Qwen3.8、unsloth、bartowski）…" : "搜索 Ollama 模型（如 qwen3.8、abliterated、gemma4、coder）…",
                text: $state.studioOnlineQuery
            )
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 11.5))
            .onSubmit {
                Task { await state.searchOnlineModels(source: state.studioCatalogSource, query: state.studioOnlineQuery) }
            }

            Button {
                Task { await state.searchOnlineModels(source: state.studioCatalogSource, query: state.studioOnlineQuery) }
            } label: {
                if state.isSearchingOnline {
                    ProgressView().controlSize(.small)
                } else {
                    Text("搜索")
                        .font(.system(size: 11.5, weight: .semibold))
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.indigo)
            .controlSize(.small)
            .disabled(state.isSearchingOnline)
        }

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(onlineQuickChips, id: \.label) { chip in
                    Button {
                        state.studioOnlineQuery = chip.query
                        Task { await state.searchOnlineModels(source: state.studioCatalogSource, query: chip.query) }
                    } label: {
                        Text(chip.label)
                            .font(.system(size: 10.5, weight: state.studioOnlineQuery == chip.query ? .semibold : .regular))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(
                                state.studioOnlineQuery == chip.query ? Color.indigo.opacity(0.2) : Color.primary.opacity(0.06),
                                in: Capsule()
                            )
                            .foregroundStyle(state.studioOnlineQuery == chip.query ? .indigo : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if let err = state.onlineSearchError, !err.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }

        if state.isSearchingOnline && currentOnlineResults.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(state.studioCatalogSource == .hfOnline ? "正在检索 HuggingFace GGUF 模型市场…" : "正在检索 Ollama 模型市场…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
        } else if currentOnlineResults.isEmpty {
            Text("未检索到匹配模型，可更换关键词后重试。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
        } else {
            LazyVStack(spacing: 8) {
                ForEach(currentOnlineResults) { item in
                    let cacheKey = state.onlineCacheKey(source: state.studioCatalogSource, modelId: item.id)
                    let isExpanded = state.studioExpandedOnlineIds.contains(cacheKey)
                    OnlineModelRow(
                        item: item,
                        source: state.studioCatalogSource,
                        selectedGpu: draftGpu,
                        isLive: isLive,
                        isBusy: state.isModelActionInFlight || state.isConfigSaving,
                        isExpanded: isExpanded,
                        isLoadingTags: state.loadingTagsKeys.contains(cacheKey),
                        tags: state.onlineTagsCache[cacheKey],
                        tagsError: state.tagsErrorByKey[cacheKey],
                        catalogModels: state.catalogModels,
                        savedDefaultModel: savedCfg.modelName,
                        onToggleExpand: {
                            if isExpanded {
                                state.studioExpandedOnlineIds.remove(cacheKey)
                            } else {
                                state.studioExpandedOnlineIds.insert(cacheKey)
                                Task { await state.fetchOnlineTags(source: state.studioCatalogSource, modelId: item.id) }
                            }
                        },
                        onAddToCatalog: { tag in
                            Task {
                                let shortLabel: String
                                if state.studioCatalogSource == .hfOnline {
                                    let repoShort = item.id.split(separator: "/").last.map(String.init) ?? item.id
                                    shortLabel = "\(repoShort) (\(tag.shortTag))"
                                } else {
                                    shortLabel = "\(item.id):\(tag.shortTag)"
                                }
                                let descPrefix = (item.description?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                                let noteStr = descPrefix ?? (state.studioCatalogSource == .hfOnline ? "来自 HuggingFace GGUF 市场 (\(item.id))" : "来自 Ollama 市场 (\(item.id))")
                                _ = await state.addCatalogModel(
                                    model: tag.tag,
                                    label: shortLabel,
                                    category: state.studioCatalogSource == .hfOnline ? "HF GGUF" : "Ollama 在线",
                                    sizeGb: max(0.5, tag.sizeGb),
                                    minGpu: tag.minGpu,
                                    ctx: min(1048576, max(4096, tag.contextLength)),
                                    notes: String(noteStr.prefix(100))
                                )
                            }
                        },
                        onSetDefault: { tag in
                            Task {
                                _ = await state.saveConfig(
                                    model: tag.tag,
                                    ctx: min(262144, max(4096, tag.contextLength))
                                )
                            }
                        },
                        onHotPull: { tag in
                            Task { await state.pullAndLoadModel(tag.tag, recommendedCtx: tag.contextLength) }
                        }
                    )
                }
            }
        }
    }

    private struct GpuChoiceCard: View {
        let profile: GpuProfile
        let isSelected: Bool
        let eligibility: GpuEligibility
        let onSelect: () -> Void

        var body: some View {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(profile.id)
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        Spacer()
                        Text("\(profile.vramGb)G")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Text(profile.cuHint)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    eligBadge
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(isSelected ? Color.indigo.opacity(0.16) : Color.primary.opacity(0.035))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(isSelected ? Color.indigo : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.5 : 0.75)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(profile.desc)
        }

        @ViewBuilder
        private var eligBadge: some View {
            switch eligibility {
            case .activeOk:
                TagPill(text: "当前号可用", tint: .green)
            case .failoverOk(let name):
                TagPill(text: "切号 \(name)", tint: .amber)
            case .unavailable:
                TagPill(text: "池内无权限", tint: .red)
            case .unknown:
                TagPill(text: profile.tier, tint: .secondary)
            }
        }
    }
}

private struct CatalogModelRow: View {
    let item: CatalogModel
    let selectedGpu: String
    let isPinned: Bool
    let isConfiguredDefault: Bool
    let isLoaded: Bool
    let isInstalled: Bool
    let isLive: Bool
    let isBusy: Bool
    let onTogglePin: () -> Void
    let onSelectDefault: (Bool) -> Void
    let onHotDeploy: () -> Void
    let onRemoveCustom: () -> Void

    private var fitsSelectedGpu: Bool {
        Double(QwenFormatters.gpuVramGb(selectedGpu)) >= (item.sizeGb + 2.0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    onTogglePin()
                } label: {
                    Image(systemName: isPinned ? "star.fill" : "star")
                        .font(.system(size: 11.5))
                        .foregroundStyle(isPinned ? Color.amber : Color.secondary.opacity(0.6))
                }
                .buttonStyle(.plain)
                .help(isPinned ? "从常用收藏中移除" : "收藏为常用模型（将置顶于快捷菜单）")

                Text(item.label)
                    .font(.system(size: 12.5, weight: .semibold))
                TagPill(text: String(format: "%.1f GB", item.sizeGb), tint: .purple)
                TagPill(text: "最低 \(item.minGpu)", tint: .secondary)
                TagPill(text: QwenFormatters.contextTag(item.recommendedCtx), tint: .teal)
                if isLoaded {
                    TagPill(text: "服务中", tint: .green)
                } else if isConfiguredDefault {
                    TagPill(text: "默认启动", tint: .indigo)
                }
                Spacer()
                TagPill(text: fitsSelectedGpu ? "适配 \(selectedGpu)" : "需更大显存", tint: fitsSelectedGpu ? .green : .orange)
            }

            Text(item.id)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            HStack(spacing: 8) {
                Text(item.notes)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                Spacer()

                if !item.builtin {
                    Button(role: .destructive) {
                        onRemoveCustom()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusy)
                }

                if !isConfiguredDefault {
                    Button("设为启动模型") {
                        onSelectDefault(true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusy)
                    .help("同时应用推荐上下文 \(QwenFormatters.contextTag(item.recommendedCtx))")
                }

                if isLive && !isLoaded {
                    Button(isInstalled ? "热加载" : "热拉取并切换") {
                        onHotDeploy()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isInstalled ? .indigo : .orange)
                    .controlSize(.small)
                    .disabled(isBusy)
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill((isLoaded || isConfiguredDefault) ? Color.indigo.opacity(0.06) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder((isLoaded || isConfiguredDefault) ? Color.indigo.opacity(0.28) : Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }
}

private struct AddCustomModelSheet: View {
    @ObservedObject var state: AppState
    let defaultGpu: String
    @Environment(\.dismiss) private var dismiss

    @State private var modelId: String = ""
    @State private var label: String = ""
    @State private var sizeGbText: String = "19.0"
    @State private var minGpu: String = "A100"
    @State private var recommendedCtx: Int = 131072
    @State private var notes: String = ""
    @State private var isSaving: Bool = false
    @State private var errorMsg: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("添加自定义 Ollama / HF GGUF 模型")
                    .font(.system(size: 14.5, weight: .bold))
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("模型 ID（必填）")
                    .font(.system(size: 11.5, weight: .semibold))
                TextField("如 qwen3:30b-a3b 或 hf.co/unsloth/Qwen3-32B-GGUF:Q4_K_M", text: $modelId)
                    .textFieldStyle(.roundedBorder)
                Text("支持官方 Ollama Library 名称以及任意 HuggingFace GGUF 仓库（hf.co/用户名/仓库:量化）。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("显示名称")
                        .font(.system(size: 11.5, weight: .semibold))
                    TextField("可选，默认取模型名", text: $label)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("体积 (GB)")
                        .font(.system(size: 11.5, weight: .semibold))
                    TextField("19.0", text: $sizeGbText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 86)
                }
            }

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text("最低显卡")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $minGpu) {
                        Text("T4 (16G)").tag("T4")
                        Text("L4 (24G)").tag("L4")
                        Text("A100 (40G)").tag("A100")
                        Text("H100 (80G)").tag("H100")
                        Text("G4 (96G)").tag("G4")
                    }
                    .labelsHidden()
                    .frame(width: 115)
                }
                Spacer()
                HStack(spacing: 6) {
                    Text("推荐上下文")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $recommendedCtx) {
                        Text("32K").tag(32768)
                        Text("64K").tag(65536)
                        Text("128K").tag(131072)
                        Text("256K").tag(262144)
                    }
                    .labelsHidden()
                    .frame(width: 85)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("备注（可选）")
                    .font(.system(size: 11.5, weight: .semibold))
                TextField("例如：代码微调版，适合 L4 / A100", text: $notes)
                    .textFieldStyle(.roundedBorder)
            }

            if !errorMsg.isEmpty {
                Text(errorMsg)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    Task {
                        isSaving = true
                        errorMsg = ""
                        let res = await state.addCatalogModel(
                            model: modelId.trimmingCharacters(in: .whitespacesAndNewlines),
                            label: label.trimmingCharacters(in: .whitespacesAndNewlines),
                            category: "自定义",
                            sizeGb: Double(sizeGbText) ?? 10.0,
                            minGpu: minGpu,
                            ctx: recommendedCtx,
                            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        isSaving = false
                        switch res {
                        case .success:
                            dismiss()
                        case .failure(let err):
                            errorMsg = err.message
                        }
                    }
                } label: {
                    Text(isSaving ? "正在保存…" : "添加到模型库")
                }
                .buttonStyle(.borderedProminent)
                .disabled(modelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
            }
        }
        .padding(18)
        .frame(width: 470)
        .onAppear {
            minGpu = defaultGpu
        }
    }
}

private struct OnlineModelRow: View {
    let item: OnlineModelItem
    let source: CatalogSourceMode
    let selectedGpu: String
    let isLive: Bool
    let isBusy: Bool
    let isExpanded: Bool
    let isLoadingTags: Bool
    let tags: [OnlineModelTag]?
    let tagsError: String?
    let catalogModels: [CatalogModel]
    let savedDefaultModel: String
    let onToggleExpand: () -> Void
    let onAddToCatalog: (OnlineModelTag) -> Void
    let onSetDefault: (OnlineModelTag) -> Void
    let onHotPull: (OnlineModelTag) -> Void

    var body: some View {
        let gpuVram = Double(QwenFormatters.gpuVramGb(selectedGpu))
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 6) {
                Text(item.id)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .textSelection(.enabled)

                if let isOfficial = item.isOfficial {
                    TagPill(text: isOfficial ? "官方" : "社区", tint: isOfficial ? .indigo : .purple)
                } else if source == .hfOnline {
                    TagPill(text: "GGUF", tint: .purple)
                }

                if let dl = item.downloads, !dl.isEmpty {
                    TagPill(text: "↓ \(dl)", tint: .secondary)
                }
                if let likes = item.likes, likes > 0 {
                    TagPill(text: "♥ \(likes)", tint: .secondary)
                }
                if let upd = item.updated, !upd.isEmpty {
                    Text(upd)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button(isExpanded ? "收起版本" : "展开版本") {
                    onToggleExpand()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let caps = item.capabilities, !caps.isEmpty {
                HStack(spacing: 5) {
                    ForEach(caps.prefix(5), id: \.self) { cap in
                        TagPill(text: cap, tint: .teal)
                    }
                }
            }

            if let desc = item.description, !desc.isEmpty {
                Text(desc)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if isExpanded {
                Divider().opacity(0.35)
                if isLoadingTags {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(source == .hfOnline ? "正在读取 HuggingFace GGUF 量化文件列表…" : "正在读取 Ollama 可拉取标签规格…")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else if let tagsError, !tagsError.isEmpty {
                    Text(tagsError)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                } else if let tags {
                    if tags.isEmpty {
                        Text("未发现可本地运行版本（可能仅提供云端/MLX 版本或无标准 GGUF 文件）")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(tags) { tag in
                                let fits = gpuVram >= (tag.sizeGb + 2.0)
                                let alreadySaved = catalogModels.contains { QwenFormatters.modelsEqual($0.id, tag.tag) }
                                let isDefault = QwenFormatters.modelsEqual(savedDefaultModel, tag.tag)
                                HStack(spacing: 6) {
                                    Text(tag.shortTag)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .lineLimit(1)
                                    TagPill(text: tag.sizeText, tint: .purple)
                                    TagPill(text: tag.contextText, tint: .teal)
                                    TagPill(text: fits ? "适配 \(selectedGpu)" : "需 \(tag.minGpu)+", tint: fits ? .green : .orange)
                                    Spacer()

                                    Button(alreadySaved ? "已收录" : "加入部署库") {
                                        onAddToCatalog(tag)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    .disabled(alreadySaved || isBusy)

                                    Button(isDefault ? "默认" : "设为默认") {
                                        onSetDefault(tag)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    .disabled(isDefault || isBusy)

                                    if isLive {
                                        Button("热拉取") {
                                            onHotPull(tag)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.orange)
                                        .controlSize(.mini)
                                        .disabled(isBusy)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }
                }
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isExpanded ? Color.indigo.opacity(0.28) : Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }
}
