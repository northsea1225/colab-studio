import SwiftUI

struct ToolsView: View {
    @ObservedObject var state: AppState
    @State private var testPrompt: String = ""
    @State private var selectedTestModel: String = ""
    @State private var showReasoning: Bool = false

    private var openaiEndpoint: String { state.openaiEndpoint }
    private var ollamaEndpoint: String { state.baseURL }

    private var effectiveTestModel: String {
        selectedTestModel.isEmpty ? state.activeModelName : selectedTestModel
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                endpointsCard
                diagnosticsCard
                preferencesCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private var endpointsCard: some View {
        SectionCard(title: "API 快捷接入", icon: "link") {
            CopyRow(title: "OpenAI / Magpie 端点", value: openaiEndpoint) {
                state.copyToClipboard(openaiEndpoint, label: " OpenAI 端点")
            }
            Divider().opacity(0.45)
            CopyRow(title: "Ollama 原生地址", value: ollamaEndpoint) {
                state.copyToClipboard(ollamaEndpoint, label: " Ollama 地址")
            }
            Divider().opacity(0.45)
            CopyRow(title: "当前模型 ID", value: state.activeModelName) {
                state.copyToClipboard(state.activeModelName, label: "模型 ID")
            }
            Divider().opacity(0.45)
            HStack(spacing: 8) {
                Text("接入代码片段")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("复制 curl") {
                    let cmd = """
                    curl \(openaiEndpoint)/chat/completions \\
                      -H "Content-Type: application/json" \\
                      -d '{"model":"\(state.activeModelName)","messages":[{"role":"user","content":"你好"}],"stream":true}'
                    """
                    state.copyToClipboard(cmd, label: " curl 命令")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("复制 Python") {
                    let py = """
                    from openai import OpenAI
                    client = OpenAI(base_url="\(openaiEndpoint)", api_key="colab")
                    resp = client.chat.completions.create(
                        model="\(state.activeModelName)",
                        messages=[{"role": "user", "content": "Hello"}],
                        stream=True,
                    )
                    """
                    state.copyToClipboard(py, label: " Python SDK 代码")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("复制 Ollama CLI") {
                    let cli = "OLLAMA_HOST=\(ollamaEndpoint) ollama run \(state.activeModelName)"
                    state.copyToClipboard(cli, label: " Ollama CLI 命令")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Divider().opacity(0.45)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本地网关目录同步（Magpie & Codex）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("把当前 Colab 已部署模型同步到本机 colab-qwen 提供方")
                        .font(.system(size: 11.5))
                }
                Spacer()
                Button {
                    Task { await state.syncMagpie() }
                } label: {
                    Label(state.isSyncingMagpie ? "同步中…" : "一键同步到 Magpie", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.small)
                .disabled(state.isSyncingMagpie)
            }
            Divider().opacity(0.45)
            CopyRow(title: "控制节点", value: "\(state.vpsLabel) · colab-qwen.service") {
                state.copyToClipboard("colab-qwen.service", label: "服务名")
            }
        }
    }

    private var diagnosticsCard: some View {
        SectionCard(title: "连通性与对话测速", icon: "stethoscope") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        Task { await state.runProbe() }
                    } label: {
                        Label(state.isProbing ? "探活中..." : "只读探活（不重置闲置）", systemImage: "waveform.path.ecg")
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(state.isProbing)

                    if state.installedModels.count > 1 {
                        Picker("", selection: $selectedTestModel) {
                            Text("当前：\(QwenFormatters.shortModelName(state.activeModelName))").tag("")
                            ForEach(state.installedModels) { m in
                                Text(m.name).tag(m.name)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 185)
                    }
                }

                HStack(spacing: 8) {
                    TextField("输入自定义测试提示词（留空默认发送连通性短语）…", text: $testPrompt)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5))
                        .onSubmit {
                            guard state.currentState == .running, !state.isTestingChat else { return }
                            Task { await state.runChatTest(model: effectiveTestModel, prompt: testPrompt, maxTokens: testPrompt.isEmpty ? 32 : 256) }
                        }

                    Button {
                        Task { await state.runChatTest(model: effectiveTestModel, prompt: testPrompt, maxTokens: testPrompt.isEmpty ? 32 : 256) }
                    } label: {
                        Label(state.isTestingChat ? "测速中…" : "发送测速", systemImage: "sparkles")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .controlSize(.small)
                    .disabled(state.isTestingChat || state.currentState != .running)
                }

                HStack(spacing: 6) {
                    Text("快捷场景：")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    quickPromptChip("连通性 OK", prompt: "")
                    quickPromptChip("中文逻辑", prompt: "用两句话解释为什么 MoE 模型推理速度快、显存占用高？")
                    quickPromptChip("Python 代码", prompt: "写一个简洁的 Python LRU 缓存装饰器示例，仅返回代码。")
                }

                Text("说明：「只读探活」不触发模型推理；「发送测速」会使用流式请求统计首字延迟（TTFT）与吞吐（tok/s），并重置 \(state.runtimeConfig.idleStopMinutes) 分钟闲置计时。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)

                if let p = state.probeResult {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: p.reachable ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(p.reachable ? .green : .red)
                            Text(p.reachable ? "端点可达 · HTTP \(p.httpCode) · \(p.latencyMs) ms" : "端点不可达 · \(p.error)")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        if p.reachable {
                            Text("模型：\(p.modelName ?? state.activeModelName) · 上下文 \(p.contextLength ?? state.runtimeConfig.contextLength) · \(p.runner ?? "ollama")")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                if let c = state.chatTestResult {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: c.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(c.ok ? .green : .orange)
                            Text(c.ok ? "推理通过 · HTTP \(c.httpCode)" : "推理失败 · \(c.error)")
                                .font(.system(size: 11.5, weight: .semibold))
                            Spacer()
                            if let ttft = c.ttftMs {
                                TagPill(text: "TTFT \(ttft)ms", tint: .teal)
                            }
                            if let tps = c.tokensPerSec {
                                TagPill(text: String(format: "%.1f tok/s", tps), tint: .green)
                            }
                            if let toks = c.outputTokens, toks > 0 {
                                TagPill(text: "\(toks) tok", tint: .indigo)
                            }
                            TagPill(text: "\(c.latencyMs)ms", tint: .secondary)
                        }
                        if let m = c.model, !m.isEmpty {
                            Text("模型：\(m)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        if let r = c.reasoning, !r.isEmpty {
                            DisclosureGroup("思考过程（\(r.count) 字符）", isExpanded: $showReasoning) {
                                Text(r)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .padding(.top, 3)
                            }
                            .font(.system(size: 10.5, weight: .medium))
                        }
                        if !c.reply.isEmpty {
                            Text(c.reply)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }
        }
    }

    @ViewBuilder
    private func quickPromptChip(_ title: String, prompt: String) -> some View {
        Button {
            testPrompt = prompt
            guard state.currentState == .running, !state.isTestingChat else { return }
            Task { await state.runChatTest(model: effectiveTestModel, prompt: prompt, maxTokens: prompt.isEmpty ? 32 : 256) }
        } label: {
            Text(title)
                .font(.system(size: 10.5))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(state.isTestingChat || state.currentState != .running)
    }

    private var preferencesCard: some View {
        SectionCard(title: "应用设置", icon: "slider.horizontal.3") {
            HStack {
                Text("运行态自动刷新")
                    .font(.system(size: 12.5))
                Spacer()
                Picker("", selection: $state.autoRefreshInterval) {
                    Text("15 秒").tag(15)
                    Text("30 秒").tag(30)
                    Text("60 秒").tag(60)
                    Text("仅手动").tag(0)
                }
                .labelsHidden()
                .frame(width: 110)
            }

            Divider().opacity(0.45)

            HStack {
                Text("顶部菜单栏显示")
                    .font(.system(size: 12.5))
                Spacer()
                Picker("", selection: $state.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases) { s in
                        Text(s.displayName).tag(s)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
            }

            Divider().opacity(0.45)

            Toggle("热切换模型后自动同步目录到 Magpie", isOn: $state.autoSyncMagpie)
                .font(.system(size: 12.5))

            Divider().opacity(0.45)

            Toggle("模型就绪与自动停机时发送系统通知", isOn: $state.notificationsEnabled)
                .font(.system(size: 12.5))
        }
    }
}

private struct SectionCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.indigo)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }
}

private struct CopyRow: View {
    let title: String
    let value: String
    let onCopy: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
            }
            Spacer()
            Button {
                onCopy()
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.bordered)
            .help("复制")
        }
    }
}
