import SwiftUI

struct AccountsView: View {
    @ObservedObject var state: AppState
    @State private var showAddSheet = false
    @State private var pendingSwitchTarget: AccountSummary?
    @State private var pendingRemoveTarget: AccountSummary?

    private var pool: AccountPoolSnapshot? { state.accountPool }
    private var accounts: [AccountSummary] { pool?.accounts ?? [] }

    var body: some View {
        VStack(spacing: 12) {
            summaryBar
            ScrollView {
                VStack(spacing: 10) {
                    if accounts.isEmpty {
                        emptyCard
                    } else {
                        ForEach(Array(accounts.enumerated()), id: \.element.id) { idx, acc in
                            AccountCard(
                                acc: acc,
                                targetGpu: state.configuredGpu,
                                canMoveUp: idx > 0,
                                canMoveDown: idx < accounts.count - 1,
                                isBusy: state.isAccountActionInFlight || state.isActionInFlight,
                                onSwitch: { handleSwitchTap(acc) },
                                onToggleEnabled: { en in
                                    Task { await state.setAccountEnabled(id: acc.id, enabled: en) }
                                },
                                onMovePriority: { moveUp in
                                    Task { await state.moveAccountPriority(id: acc.id, moveUp: moveUp) }
                                },
                                onRename: { newLabel in
                                    Task { await state.renameAccount(id: acc.id, label: newLabel) }
                                },
                                onRemove: { pendingRemoveTarget = acc }
                            )
                        }
                    }
                }
                .padding(.bottom, 16)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .sheet(isPresented: $showAddSheet) {
            AddAccountSheet(state: state)
        }
        .alert("切换账号将停止当前 GPU 实例", isPresented: Binding(
            get: { pendingSwitchTarget != nil },
            set: { if !$0 { pendingSwitchTarget = nil } }
        )) {
            Button("取消", role: .cancel) { pendingSwitchTarget = nil }
            Button("停止旧实例并切换", role: .destructive) {
                if let target = pendingSwitchTarget {
                    pendingSwitchTarget = nil
                    Task { await state.switchAccount(id: target.id, stopFirst: true) }
                }
            }
        } message: {
            Text("当前仍有运行中的 Colab 会话。为防止产生孤儿计费实例，将先停止旧账号会话，再切换到 \(pendingSwitchTarget?.email ?? "")。")
        }
        .alert("确认移除该账号？", isPresented: Binding(
            get: { pendingRemoveTarget != nil },
            set: { if !$0 { pendingRemoveTarget = nil } }
        )) {
            Button("取消", role: .cancel) { pendingRemoveTarget = nil }
            Button("移除凭据", role: .destructive) {
                if let target = pendingRemoveTarget {
                    pendingRemoveTarget = nil
                    Task { await state.removeAccount(id: target.id) }
                }
            }
        } message: {
            Text("将从 \(state.vpsLabel) 删除 \(pendingRemoveTarget?.email ?? "") 的 OAuth 凭据文件。")
        }
        .onAppear {
            if state.accountPool == nil {
                Task { await state.refreshAccounts() }
            }
        }
    }

    private var summaryBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("共 \(accounts.count) 个账号 · 目标卡 \(state.configuredGpu)")
                        .font(.system(size: 13, weight: .semibold))
                    Text("池总余额 \(QwenFormatters.cuText(pool?.totalCu)) · 低于 \(Int(pool?.minCu ?? 10)) CU 触发换号")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    showAddSheet = true
                } label: {
                    Label("添加账号", systemImage: "plus")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.small)

                Button {
                    Task { await state.refreshAccounts() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.isAccountsLoading)
                .help("实时探测全部账号余额与 GPU 权限")
            }

            HStack(spacing: 12) {
                Toggle(isOn: Binding(
                    get: { pool?.autoFailover ?? true },
                    set: { val in Task { await state.setAutoFailover(val) } }
                )) {
                    Text("自动切换到备用账号")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(.checkbox)

                Spacer()

                HStack(spacing: 5) {
                    Text("换号阈值")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { Int((pool?.minCu ?? 10.0).rounded()) },
                        set: { val in Task { await state.setPoolMinCu(Double(val)) } }
                    )) {
                        Text("5 CU").tag(5)
                        Text("10 CU").tag(10)
                        Text("20 CU").tag(20)
                        Text("50 CU").tag(50)
                        if ![5, 10, 20, 50].contains(Int((pool?.minCu ?? 10.0).rounded())) {
                            Text("\(Int((pool?.minCu ?? 10.0).rounded())) CU").tag(Int((pool?.minCu ?? 10.0).rounded()))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 78)
                    .controlSize(.small)
                    .disabled(state.isAccountActionInFlight)
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    private var emptyCard: some View {
        VStack(spacing: 8) {
            Text(state.isAccountsLoading ? "正在读取账号池…" : "暂无账号数据")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Button("立即刷新") {
                Task { await state.refreshAccounts() }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func handleSwitchTap(_ acc: AccountSummary) {
        let anyRunning = state.currentState == .running
            || state.currentState == .starting
            || (pool?.serviceActive == "active")
            || accounts.contains(where: { $0.isRunning })
        if anyRunning {
            pendingSwitchTarget = acc
        } else {
            Task { await state.switchAccount(id: acc.id, stopFirst: false) }
        }
    }
}

private struct AccountCard: View {
    let acc: AccountSummary
    let targetGpu: String
    let canMoveUp: Bool
    let canMoveDown: Bool
    let isBusy: Bool
    let onSwitch: () -> Void
    let onToggleEnabled: (Bool) -> Void
    let onMovePriority: (Bool) -> Void
    let onRename: (String) -> Void
    let onRemove: () -> Void

    @State private var showRenamePopover = false
    @State private var renameDraft = ""

    private var targetOk: Bool {
        acc.eligibleGpus.contains(targetGpu)
    }

    private var tierColor: Color {
        if acc.tierHint == "Ultra" { return .amber }
        if acc.a100Eligible { return .indigo }
        return .red
    }

    private var cuDisplayText: String {
        acc.authOk ? QwenFormatters.cuText(acc.cuBalance) : "凭据失效"
    }

    private var cuColor: Color {
        acc.authOk ? Color.primary : Color.red
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            headerRow
            cuRow

            if !acc.error.isEmpty {
                Text(acc.error)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }

            Divider().opacity(0.4)
            footerRow
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(acc.isActive ? Color.green.opacity(0.06) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(acc.isActive ? Color.green.opacity(0.28) : Color.primary.opacity(0.08), lineWidth: acc.isActive ? 1 : 0.75)
        )
    }

    private var headerRow: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(acc.isRunning ? Color.orange : (acc.isActive ? Color.green : Color.secondary.opacity(0.35)))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    TagPill(text: "#\(acc.priority)", tint: .secondary)
                    Text(acc.label)
                        .font(.system(size: 13.5, weight: .semibold))
                    Button {
                        renameDraft = acc.label
                        showRenamePopover = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    .help("修改账号备注名")
                    .popover(isPresented: $showRenamePopover, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("修改账号备注名")
                                .font(.system(size: 12, weight: .semibold))
                            TextField("输入新备注", text: $renameDraft)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 190)
                                .onSubmit {
                                    let t = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !t.isEmpty {
                                        showRenamePopover = false
                                        onRename(t)
                                    }
                                }
                            HStack {
                                Spacer()
                                Button("取消") { showRenamePopover = false }
                                    .controlSize(.small)
                                Button("保存") {
                                    let t = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !t.isEmpty {
                                        showRenamePopover = false
                                        onRename(t)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(12)
                    }
                    if acc.isActive {
                        TagPill(text: "当前", tint: .green)
                    }
                    if acc.isRunning {
                        TagPill(text: "\(acc.hardware ?? "GPU") 运行中", tint: .orange)
                    }
                }
                Text(acc.email)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            TagPill(text: acc.tierHint, tint: tierColor)
        }
    }

    private var cuRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(cuDisplayText)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(cuColor)
                .monospacedDigit()

            if acc.cuFetched {
                TagPill(text: targetOk ? "\(targetGpu) ✓" : "无 \(targetGpu)", tint: targetOk ? .teal : .red)
                ForEach(acc.eligibleGpus.filter { $0 != targetGpu }.prefix(3), id: \.self) { g in
                    TagPill(text: g, tint: g == "H100" ? .amber : .secondary)
                }
            }
            Spacer()
            if let rate = acc.usageRate, rate > 0.01, (acc.activeAssignments ?? 0) > 0 {
                Text(String(format: "%.2f CU/h", rate))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var footerRow: some View {
        HStack(spacing: 10) {
            if !acc.isActive {
                Button {
                    onSwitch()
                } label: {
                    Label("切换使用", systemImage: "arrow.left.arrow.right")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy || !acc.authOk)
            } else {
                Text("启动将优先使用此账号")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 3) {
                Button {
                    onMovePriority(true)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy || !canMoveUp)
                .help("提高自动选号优先级")

                Button {
                    onMovePriority(false)
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy || !canMoveDown)
                .help("降低自动选号优先级")
            }

            Toggle("启用", isOn: Binding(
                get: { acc.enabled },
                set: { onToggleEnabled($0) }
            ))
            .toggleStyle(.checkbox)
            .font(.system(size: 11))
            .disabled(isBusy)

            Button(role: .destructive) {
                onRemove()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isBusy || acc.isRunning)
            .help(acc.isRunning ? "运行中的账号不可移除" : "移除此账号")
        }
    }
}

private struct AddAccountSheet: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var label: String = ""
    @State private var authURL: String = ""
    @State private var code: String = ""
    @State private var activateAfterAdd: Bool = false
    @State private var isStarting: Bool = false
    @State private var isFinishing: Bool = false
    @State private var errorMsg: String = ""

    private var serviceBusy: Bool {
        state.currentState == .running || state.currentState == .starting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("添加 Google Colab 账号")
                    .font(.system(size: 15, weight: .bold))
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("1. 填写备注名并打开 Google 授权页")
                    .font(.system(size: 12, weight: .semibold))
                TextField("备注名（可选，例如 Ultra-2 或 Pro 备用）", text: $label)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 8) {
                    Button {
                        Task {
                            isStarting = true
                            errorMsg = ""
                            let res = await state.beginAddAccount(label: label.trimmingCharacters(in: .whitespaces))
                            isStarting = false
                            switch res {
                            case .success(let url): authURL = url
                            case .failure(let err): errorMsg = err.message
                            }
                        }
                    } label: {
                        Label(isStarting ? "正在生成授权链接…" : "打开 Google 授权页", systemImage: "safari")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .disabled(isStarting || isFinishing)

                    if !authURL.isEmpty {
                        Button("复制链接") {
                            state.copyToClipboard(authURL, label: "授权链接")
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("2. 授权完成后，粘贴页面返回的 Authorization Code")
                    .font(.system(size: 12, weight: .semibold))
                TextField("粘贴 authorization code（例如 4/0A...）", text: $code)
                    .textFieldStyle(.roundedBorder)

                Toggle("添加后立即设为当前账号", isOn: $activateAfterAdd)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                    .disabled(serviceBusy)
                if serviceBusy {
                    Text("当前有实例运行中，新账号将先加入备用池。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }

            if !errorMsg.isEmpty {
                Text(errorMsg)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    Task {
                        isFinishing = true
                        errorMsg = ""
                        let res = await state.finishAddAccount(
                            code: code.trimmingCharacters(in: .whitespacesAndNewlines),
                            alias: "",
                            label: label.trimmingCharacters(in: .whitespaces),
                            activate: activateAfterAdd && !serviceBusy
                        )
                        isFinishing = false
                        switch res {
                        case .success:
                            dismiss()
                        case .failure(let err):
                            errorMsg = err.message
                        }
                    }
                } label: {
                    Text(isFinishing ? "正在验证…" : "验证并添加")
                }
                .buttonStyle(.borderedProminent)
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isFinishing)
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}
