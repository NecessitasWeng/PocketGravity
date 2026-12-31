import SwiftUI
import UIKit

struct SettingsView: View {
    @ObservedObject var engine: AgentEngine
    var onDismiss: (() -> Void)? = nil
    @ObservedObject private var usageTracker = UsageTracker.shared

    @State private var editingProfile: ProviderProfile?
    @State private var searchKeyDraft: String = ""

    var body: some View {
        NavigationView {
            Form {
                // Token Usage Dashboard Link
                Section(header: Text("Token 用量仪表盘")) {
                    NavigationLink(destination: UsageView()) {
                        HStack(spacing: 12) {
                            Image(systemName: "chart.bar.fill")
                                .font(.system(size: 17))
                                .foregroundColor(PGTheme.accentCyan)
                                .frame(width: 28, height: 28)
                                .background(PGTheme.accentCyan.opacity(0.14))
                                .cornerRadius(7)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("用量统计 · Token 消耗")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(PGTheme.primaryText)
                                Text("今日 \(usageTracker.todayRecord.requests) 次请求 · 本次会话 \(UsageTracker.formatTokenCount(usageTracker.sessionTokens.totalTokens))")
                                    .font(.caption)
                                    .foregroundColor(PGTheme.secondaryText)
                            }

                            Spacer()

                            Text(UsageTracker.formatTokenCount(usageTracker.todayRecord.totalTokens))
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundColor(PGTheme.accentIndigo)
                        }
                        .padding(.vertical, 2)
                    }
                }

                // Provider Profiles (API Key + OAuth)
                Section(
                    header: Text("模型与认证配置（点击设为当前，点右侧图标编辑）"),
                    footer: Text("支持 OpenAI 通用接口 / 第三方中转站 API Key，以及 OpenRouter 一键 OAuth PKCE、通用 OAuth 2.0 PKCE 和设备码授权。")
                ) {
                    ForEach(engine.profiles) { profile in
                        HStack(spacing: 10) {
                            Button(action: { engine.selectProfile(profile.id) }) {
                                HStack(spacing: 10) {
                                    Image(systemName: profile.id == engine.activeProfile.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundColor(profile.id == engine.activeProfile.id ? PGTheme.accentCyan : PGTheme.secondaryText)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(profile.name)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundColor(PGTheme.primaryText)
                                            Text(profile.authMode.shortBadge)
                                                .font(.system(size: 10, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(profile.authMode.isOAuth ? PGTheme.accentCyan.opacity(0.16) : PGTheme.accentIndigo.opacity(0.16))
                                                .foregroundColor(profile.authMode.isOAuth ? PGTheme.accentCyan : PGTheme.accentIndigo)
                                                .cornerRadius(4)
                                        }
                                        Text("\(profile.model) · \(profile.baseURL)")
                                            .font(.caption)
                                            .foregroundColor(PGTheme.secondaryText)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Button(action: { editingProfile = profile }) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 16))
                                    .foregroundColor(PGTheme.accentIndigo)
                                    .padding(6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { engine.profiles[$0].id }
                        for id in ids {
                            engine.deleteProfile(id)
                        }
                    }

                    Menu {
                        Button("OpenAI / 通用中转 (API Key)") { addAndEdit(.openAIPreset()) }
                        Button("OpenRouter 一键 OAuth (PKCE)") { addAndEdit(.openRouterOAuthPreset()) }
                        Button("DeepSeek (API Key)") { addAndEdit(.deepSeekPreset()) }
                        Button("硅基流动 SiliconFlow (API Key)") { addAndEdit(.siliconFlowPreset()) }
                        Button("Moonshot Kimi (API Key)") { addAndEdit(.moonshotPreset()) }
                        Button("局域网 Ollama (免 Key)") { addAndEdit(.ollamaLocalPreset()) }
                        Divider()
                        Button("自定义 OAuth 2.0 (PKCE + Refresh)") { addAndEdit(.customOAuthPKCEPreset()) }
                        Button("自定义 OAuth 2.0 设备码 (Device Flow)") { addAndEdit(.customDeviceFlowPreset()) }
                    } label: {
                        Label("添加新接口 / OAuth 配置", systemImage: "plus.circle.fill")
                            .foregroundColor(PGTheme.accentIndigo)
                    }
                }

                // Web Search Engine Settings
                Section(
                    header: Text("联网搜索后端"),
                    footer: Text("默认「Bing 免费检索」无需额外 API Key 且直连友好，失败时自动兜底 DuckDuckGo。")
                ) {
                    Picker("搜索引擎", selection: $engine.settings.searchEngine) {
                        ForEach(SearchEngineKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .onChange(of: engine.settings.searchEngine) { newKind in
                        engine.saveSettings()
                        searchKeyDraft = SecureVault.shared.searchAPIKey(for: newKind)
                    }

                    if engine.settings.searchEngine == .searxng {
                        TextField("SearXNG 地址，例如 https://search.example.com", text: $engine.settings.searxngURL)
                            .keyboardType(.URL)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .onChange(of: engine.settings.searxngURL) { _ in engine.saveSettings() }
                    }

                    if engine.settings.searchEngine.requiresAPIKey {
                        SecureField("输入 \(engine.settings.searchEngine.rawValue.uppercased()) API Key", text: $searchKeyDraft)
                            .onChange(of: searchKeyDraft) { newVal in
                                SecureVault.shared.setSearchAPIKey(newVal, for: engine.settings.searchEngine)
                            }
                    }
                }

                // Agent Autonomy & Tools
                Section(
                    header: Text("Agent 执行与后台保活"),
                    footer: Text("「后台持续运行」仅在 Agent 正在思考或流式回复期间启用 0 音量混音保活（不打断音乐/视频），回答结束后立即释放，避免切后台或锁屏导致网络中断。")
                ) {
                    Toggle("后台持续运行（防切后台断网）", isOn: $engine.settings.keepAliveInBackground)
                        .onChange(of: engine.settings.keepAliveInBackground) { _ in engine.saveSettings() }

                    Toggle("后台完成时发送系统通知", isOn: $engine.settings.notifyOnBackgroundComplete)
                        .onChange(of: engine.settings.notifyOnBackgroundComplete) { enabled in
                            engine.saveSettings()
                            if enabled {
                                BackgroundExecutionManager.shared.requestNotificationPermissionIfNeeded()
                            }
                        }

                    Picker("工具审批策略", selection: $engine.settings.approvalPolicy) {
                        ForEach(ApprovalPolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                    .onChange(of: engine.settings.approvalPolicy) { _ in engine.saveSettings() }

                    Stepper("单轮最大自主步数：\(engine.settings.maxAgentSteps) 步", value: $engine.settings.maxAgentSteps, in: 1...30)
                        .onChange(of: engine.settings.maxAgentSteps) { _ in engine.saveSettings() }

                    Toggle("联网搜索与网页正文抓取", isOn: $engine.settings.webToolsEnabled)
                        .onChange(of: engine.settings.webToolsEnabled) { _ in engine.saveSettings() }

                    Toggle("本地工作区文件读写", isOn: $engine.settings.workspaceToolsEnabled)
                        .onChange(of: engine.settings.workspaceToolsEnabled) { _ in engine.saveSettings() }

                    Toggle("本地 JavaScript 沙盒运算", isOn: $engine.settings.jsSandboxEnabled)
                        .onChange(of: engine.settings.jsSandboxEnabled) { _ in engine.saveSettings() }

                    Toggle("跨会话长期记忆", isOn: $engine.settings.memoryEnabled)
                        .onChange(of: engine.settings.memoryEnabled) { _ in engine.saveSettings() }

                    Toggle("iPhone 剪贴板工具", isOn: $engine.settings.clipboardToolEnabled)
                        .onChange(of: engine.settings.clipboardToolEnabled) { _ in engine.saveSettings() }

                    Toggle("Apple 快捷指令联动", isOn: $engine.settings.shortcutsToolEnabled)
                        .onChange(of: engine.settings.shortcutsToolEnabled) { _ in engine.saveSettings() }

                    Toggle("触感反馈 (Haptics)", isOn: $engine.settings.hapticsEnabled)
                        .onChange(of: engine.settings.hapticsEnabled) { _ in engine.saveSettings() }
                }

                // Custom System Prompt
                Section(header: Text("自定义全局系统提示词（留空使用内置 Antigravity 提示）")) {
                    TextEditor(text: $engine.settings.systemPromptOverride)
                        .frame(minHeight: 90)
                        .font(.system(size: 13))
                        .onChange(of: engine.settings.systemPromptOverride) { _ in engine.saveSettings() }
                }

                // About
                Section(header: Text("关于 PocketGravity")) {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("2.2.1 (Kettu Workbench · iOS 15.0+)")
                            .foregroundColor(PGTheme.secondaryText)
                    }
                    HStack {
                        Text("回调 URL Scheme")
                        Spacer()
                        Text("pocketgravity://oauth/callback")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(PGTheme.secondaryText)
                    }
                }
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if let dismiss = onDismiss {
                        Button("完成") { dismiss() }
                    }
                }
            }
            .sheet(item: $editingProfile) { profile in
                ProviderEditorSheet(profile: profile) { updated in
                    engine.saveProfile(updated)
                    engine.selectProfile(updated.id)
                }
            }
            .onAppear {
                searchKeyDraft = SecureVault.shared.searchAPIKey(for: engine.settings.searchEngine)
            }
        }
        .navigationViewStyle(.stack)
    }

    private func addAndEdit(_ preset: ProviderProfile) {
        engine.saveProfile(preset)
        engine.selectProfile(preset.id)
        editingProfile = preset
    }
}

// MARK: - Provider & OAuth Editor Sheet

private struct ProviderEditorSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    @State var profile: ProviderProfile
    let onSave: (ProviderProfile) -> Void

    @State private var apiKeyDraft: String = ""
    @State private var revealKey: Bool = false
    @State private var oauthSecretDraft: String = ""
    @State private var tokenStatusText: String = ""

    @State private var isAuthenticating = false
    @State private var authMessage: String?
    @State private var authIsError = false

    @State private var deviceChallenge: DeviceCodeChallenge?
    @State private var devicePollTask: Task<Void, Never>?

    @State private var fetchedModels: [String] = []
    @State private var isFetchingModels = false
    @State private var showModelPicker = false
    @State private var modelFilterText = ""

    @State private var isTesting = false
    @State private var testResult: String?

    @State private var newHeaderKey: String = ""
    @State private var newHeaderValue: String = ""

    var body: some View {
        NavigationView {
            Form {
                // Basic Profile Info
                Section(header: Text("接口配置")) {
                    TextField("配置名称", text: $profile.name)
                    TextField("Base URL（如 https://api.openai.com/v1）", text: $profile.baseURL)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)

                    HStack {
                        TextField("模型名称（如 gpt-4o-mini）", text: $profile.model)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                        Button(action: fetchModelsAction) {
                            if isFetchingModels {
                                ProgressView().scaleEffect(0.8)
                            } else {
                                Text("拉取模型")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(PGTheme.accentCyan)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    Picker("认证方式", selection: $profile.authMode) {
                        ForEach(ProviderAuthMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                }

                // Credentials Section by Auth Mode
                switch profile.authMode {
                case .apiKey:
                    apiKeySection

                case .openRouterOAuth:
                    openRouterOAuthSection

                case .oauth2PKCE:
                    genericPKCESection

                case .oauth2DeviceFlow:
                    deviceFlowSection
                }

                // Feedback Banner
                if let msg = authMessage {
                    Section {
                        Text(msg)
                            .font(.caption)
                            .foregroundColor(authIsError ? PGTheme.accentRose : PGTheme.accentEmerald)
                    }
                }

                // Model Capabilities & Parameters
                Section(
                    header: Text("推理参数与思考程度"),
                    footer: Text("开启思考程度后（如 low / medium / high / xhigh），请求会自动携带 Responses API 的 reasoning.effort 参数，并自动省略 temperature 以兼容 GPT-5 / o3 / o4 系列模型。")
                ) {
                    Picker("思考程度 (Effort)", selection: $profile.reasoningEffort) {
                        ForEach(ReasoningEffort.allCases) { effort in
                            Text(effort.displayName).tag(effort)
                        }
                    }

                    if profile.reasoningEffort != .off && profile.reasoningEffort != .none {
                        Picker("思考摘要 (Summary)", selection: $profile.reasoningSummary) {
                            ForEach(ReasoningSummaryMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("Temperature")
                            Spacer()
                            Text(String(format: "%.2f", profile.temperature))
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundColor(PGTheme.secondaryText)
                        }
                        Slider(value: $profile.temperature, in: 0...1.5, step: 0.05)
                    }

                    Stepper("Max Output Tokens：\(profile.maxTokens)", value: $profile.maxTokens, in: 256...65536, step: 512)
                    Toggle("启用流式输出 (SSE)", isOn: $profile.streamEnabled)
                    Toggle("支持 Function Calling 工具调用", isOn: $profile.supportsTools)
                    Toggle("支持多模态图片识别 (Vision)", isOn: $profile.supportsVision)
                }

                // Custom HTTP Headers
                customHeadersSection

                // Connection Test
                Section {
                    Button(action: testConnectionAction) {
                        HStack {
                            Spacer()
                            if isTesting {
                                ProgressView().padding(.trailing, 6)
                            }
                            Text(isTesting ? "正在测试连通性..." : "测试接口连通性")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                        }
                    }
                    .disabled(isTesting)

                    if let res = testResult {
                        Text(res)
                            .font(.caption)
                            .foregroundColor(res.hasPrefix("连接成功") ? PGTheme.accentEmerald : PGTheme.accentRose)
                    }
                }
            }
            .navigationTitle("编辑接口")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        devicePollTask?.cancel()
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        devicePollTask?.cancel()
                        commitPendingHeaderDraft()
                        persistSecrets()
                        onSave(profile)
                        presentationMode.wrappedValue.dismiss()
                    }
                    .font(.system(size: 15, weight: .semibold))
                }
            }
            .sheet(isPresented: $showModelPicker) {
                NavigationView {
                    List {
                        ForEach(filteredFetchedModels, id: \.self) { m in
                            Button(action: {
                                profile.model = m
                                showModelPicker = false
                            }) {
                                HStack {
                                    Text(m)
                                        .font(.system(size: 14, design: .monospaced))
                                        .foregroundColor(PGTheme.primaryText)
                                    Spacer()
                                    if m == profile.model {
                                        Image(systemName: "checkmark").foregroundColor(PGTheme.accentCyan)
                                    }
                                }
                            }
                        }
                    }
                    .searchable(text: $modelFilterText, prompt: "筛选模型名称")
                    .navigationTitle("可用模型 (\(fetchedModels.count))")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("完成") { showModelPicker = false }
                        }
                    }
                }
                .navigationViewStyle(.stack)
            }
            .onAppear {
                apiKeyDraft = SecureVault.shared.apiKey(for: profile.id)
                oauthSecretDraft = SecureVault.shared.oauthClientSecret(for: profile.id)
                refreshTokenStatusLabel()
            }
            .onDisappear {
                devicePollTask?.cancel()
            }
        }
        .navigationViewStyle(.stack)
    }

    private var filteredFetchedModels: [String] {
        let q = modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return fetchedModels }
        return fetchedModels.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    private var sortedHeaderKeys: [String] {
        profile.customHeaders.keys.sorted()
    }

    private var customHeadersSection: some View {
        Section(
            header: Text("自定义请求头 (HTTP Headers)"),
            footer: Text("用于网关鉴权或服务商文档要求的附加请求头（如 HTTP-Referer、X-Title 等）。")
        ) {
            if !sortedHeaderKeys.isEmpty {
                ForEach(sortedHeaderKeys, id: \.self) { key in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(key)
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundColor(PGTheme.primaryText)
                            Text(profile.customHeaders[key] ?? "")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(PGTheme.secondaryText)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button(action: {
                            profile.customHeaders.removeValue(forKey: key)
                        }) {
                            Image(systemName: "trash")
                                .font(.system(size: 13))
                                .foregroundColor(PGTheme.accentRose)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                }
            }

            TextField("Header 名称（如 HTTP-Referer / X-Title）", text: $newHeaderKey)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .font(.system(size: 13, design: .monospaced))

            TextField("Header 值", text: $newHeaderValue)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .font(.system(size: 13, design: .monospaced))

            Button(action: commitPendingHeaderDraft) {
                Label("添加 / 更新请求头", systemImage: "plus.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(PGTheme.accentIndigo)
            }
            .disabled(newHeaderKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func commitPendingHeaderDraft() {
        let k = OpenAIClient.sanitizeHeaderName(newHeaderKey)
        let v = newHeaderValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        if OpenAIClient.isForbiddenHeaderName(k) {
            authIsError = true
            authMessage = "请求头「\(k)」属于 HTTP/2 传输层保留头，修改会导致连接/SSL 异常，已自动拦截。"
            return
        }
        profile.customHeaders[k] = v
        newHeaderKey = ""
        newHeaderValue = ""
    }

    // MARK: - Auth Mode Sections

    private var apiKeySection: some View {
        Section(header: Text("API Key 凭据"), footer: Text("凭据仅保存在你的 iPhone 本地安全保险库中（Keychain + AES-GCM 自动兜底），绝不上传到任何第三方服务器。")) {
            HStack {
                if revealKey {
                    TextField("sk-...", text: $apiKeyDraft)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .font(.system(size: 13, design: .monospaced))
                } else {
                    SecureField("sk-...", text: $apiKeyDraft)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
                Button(action: { revealKey.toggle() }) {
                    Image(systemName: revealKey ? "eye.slash" : "eye")
                        .foregroundColor(PGTheme.secondaryText)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var openRouterOAuthSection: some View {
        Section(
            header: Text("OpenRouter 一键 OAuth (PKCE)"),
            footer: Text("点击登录将打开 OpenRouter 官方授权页，通过 App 内置本地回环回调安全换取你的专属 OpenRouter Key，无需手动复制粘贴。")
        ) {
            HStack {
                Text("当前状态")
                Spacer()
                Text(apiKeyDraft.isEmpty ? "未授权" : "已授权 (\(apiKeyDraft.prefix(12))...)")
                    .font(.caption)
                    .foregroundColor(apiKeyDraft.isEmpty ? PGTheme.secondaryText : PGTheme.accentEmerald)
            }

            Button(action: {
                Task {
                    isAuthenticating = true
                    authMessage = nil
                    do {
                        if profile.baseURL.isEmpty {
                            profile.baseURL = "https://openrouter.ai/api/v1"
                        }
                        let key = try await OAuthService.shared.authenticateOpenRouter(profile: profile)
                        apiKeyDraft = key
                        authIsError = false
                        authMessage = "OpenRouter OAuth 登录成功，已自动获取并保存 API Key！"
                    } catch {
                        authIsError = true
                        authMessage = error.localizedDescription
                    }
                    isAuthenticating = false
                }
            }) {
                HStack {
                    Spacer()
                    if isAuthenticating {
                        ProgressView().padding(.trailing, 6)
                    }
                    Image(systemName: "person.badge.key.fill")
                    Text(isAuthenticating ? "正在拉起授权..." : "使用 OpenRouter OAuth 一键登录")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                }
                .foregroundColor(PGTheme.accentCyan)
            }
            .disabled(isAuthenticating)

            if !apiKeyDraft.isEmpty {
                Button("清除已授权 Key", role: .destructive) {
                    apiKeyDraft = ""
                    SecureVault.shared.setAPIKey("", for: profile.id)
                    authMessage = "已清除授权凭据"
                    authIsError = false
                }
            }
        }
    }

    private var genericPKCESection: some View {
        Section(
            header: Text("通用 OAuth 2.0 (PKCE + 自动刷新)"),
            footer: Text("支持任何标准 OAuth 2.0 授权服务器（如企业 AI 网关、LiteLLM/NewAPI SSO、Google/GitHub/Azure 等）。回环模式回调为 \(profile.oauthConfig.effectiveRedirectURI)。")
        ) {
            TextField("Authorization URL", text: $profile.oauthConfig.authorizationURL)
                .keyboardType(.URL).autocapitalization(.none).disableAutocorrection(true)
            TextField("Token URL", text: $profile.oauthConfig.tokenURL)
                .keyboardType(.URL).autocapitalization(.none).disableAutocorrection(true)
            TextField("Client ID", text: $profile.oauthConfig.clientID)
                .autocapitalization(.none).disableAutocorrection(true)
            SecureField("Client Secret（PKCE 公开客户端可留空）", text: $oauthSecretDraft)
                .autocapitalization(.none).disableAutocorrection(true)
            TextField("Scopes（空格分隔）", text: $profile.oauthConfig.scopes)
                .autocapitalization(.none).disableAutocorrection(true)

            Toggle("使用本地回环回调 (127.0.0.1)", isOn: $profile.oauthConfig.useLoopbackRedirect)

            if profile.oauthConfig.useLoopbackRedirect {
                Stepper("回环端口：\(profile.oauthConfig.loopbackPort)", value: $profile.oauthConfig.loopbackPort, in: 1025...65000, step: 1)
            } else {
                TextField("自定义 Redirect URI", text: $profile.oauthConfig.customRedirectURI)
                    .autocapitalization(.none).disableAutocorrection(true)
            }

            HStack {
                Text("Token 状态")
                Spacer()
                Text(tokenStatusText)
                    .font(.caption)
                    .foregroundColor(tokenStatusText.contains("有效") ? PGTheme.accentEmerald : PGTheme.secondaryText)
            }

            Button(action: {
                Task {
                    persistSecrets()
                    isAuthenticating = true
                    authMessage = nil
                    do {
                        let tokenSet = try await OAuthService.shared.authenticateGenericPKCE(profile: profile)
                        refreshTokenStatusLabel()
                        authIsError = false
                        authMessage = "OAuth 2.0 授权成功！（\(tokenSet.statusSummary)）"
                    } catch {
                        authIsError = true
                        authMessage = error.localizedDescription
                    }
                    isAuthenticating = false
                }
            }) {
                HStack {
                    Spacer()
                    if isAuthenticating { ProgressView().padding(.trailing, 6) }
                    Image(systemName: "lock.shield.fill")
                    Text(isAuthenticating ? "等待授权回调..." : "启动 OAuth 2.0 PKCE 登录")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                }
                .foregroundColor(PGTheme.accentCyan)
            }
            .disabled(isAuthenticating)

            if SecureVault.shared.oauthTokenSet(for: profile.id)?.refreshToken != nil {
                Button("手动刷新 Access Token") {
                    Task {
                        persistSecrets()
                        do {
                            let newSet = try await OAuthService.shared.refreshOAuthToken(profile: profile)
                            refreshTokenStatusLabel()
                            authIsError = false
                            authMessage = "刷新成功：\(newSet.statusSummary)"
                        } catch {
                            authIsError = true
                            authMessage = error.localizedDescription
                        }
                    }
                }
            }

            if SecureVault.shared.oauthTokenSet(for: profile.id) != nil {
                Button("退出 OAuth 登录", role: .destructive) {
                    SecureVault.shared.setOAuthTokenSet(nil, for: profile.id)
                    refreshTokenStatusLabel()
                    authMessage = "已注销当前 OAuth Token"
                    authIsError = false
                }
            }
        }
    }

    private var deviceFlowSection: some View {
        Section(
            header: Text("OAuth 2.0 设备码授权 (RFC 8628)"),
            footer: Text("适合 GitHub Models / CLI 型网关等支持 Device Authorization Grant 的服务。")
        ) {
            TextField("Device Auth URL", text: $profile.oauthConfig.deviceAuthorizationURL)
                .keyboardType(.URL).autocapitalization(.none).disableAutocorrection(true)
            TextField("Token URL", text: $profile.oauthConfig.tokenURL)
                .keyboardType(.URL).autocapitalization(.none).disableAutocorrection(true)
            TextField("Client ID", text: $profile.oauthConfig.clientID)
                .autocapitalization(.none).disableAutocorrection(true)
            SecureField("Client Secret（可选）", text: $oauthSecretDraft)
                .autocapitalization(.none).disableAutocorrection(true)
            TextField("Scopes", text: $profile.oauthConfig.scopes)
                .autocapitalization(.none).disableAutocorrection(true)

            HStack {
                Text("Token 状态")
                Spacer()
                Text(tokenStatusText)
                    .font(.caption)
                    .foregroundColor(tokenStatusText.contains("有效") ? PGTheme.accentEmerald : PGTheme.secondaryText)
            }

            if let ch = deviceChallenge {
                VStack(alignment: .leading, spacing: 8) {
                    Text("设备验证码（已自动复制）：")
                        .font(.caption)
                        .foregroundColor(PGTheme.secondaryText)
                    Text(ch.userCode)
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .foregroundColor(PGTheme.accentCyan)
                    Button("打开浏览器输入验证码") {
                        let target = ch.verificationURIComplete ?? ch.verificationURI
                        if let u = URL(string: target) {
                            UIApplication.shared.open(u, options: [:], completionHandler: nil)
                        }
                    }
                    .font(.system(size: 14, weight: .semibold))
                }
                .padding(.vertical, 4)
            }

            Button(action: startDeviceFlowAction) {
                HStack {
                    Spacer()
                    if isAuthenticating { ProgressView().padding(.trailing, 6) }
                    Text(isAuthenticating ? "等待浏览器确认中..." : "获取设备码并登录")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                }
                .foregroundColor(PGTheme.accentCyan)
            }
            .disabled(isAuthenticating)

            if SecureVault.shared.oauthTokenSet(for: profile.id) != nil {
                Button("退出 OAuth 登录", role: .destructive) {
                    SecureVault.shared.setOAuthTokenSet(nil, for: profile.id)
                    refreshTokenStatusLabel()
                    authMessage = "已清除设备码 Token"
                    authIsError = false
                }
            }
        }
    }

    // MARK: - Actions

    private func persistSecrets() {
        SecureVault.shared.setAPIKey(apiKeyDraft, for: profile.id)
        SecureVault.shared.setOAuthClientSecret(oauthSecretDraft, for: profile.id)
    }

    private func refreshTokenStatusLabel() {
        if let set = SecureVault.shared.oauthTokenSet(for: profile.id) {
            tokenStatusText = set.statusSummary
        } else {
            tokenStatusText = "未登录"
        }
    }

    private func startDeviceFlowAction() {
        persistSecrets()
        devicePollTask?.cancel()
        isAuthenticating = true
        authMessage = nil

        devicePollTask = Task {
            do {
                let challenge = try await OAuthService.shared.startDeviceAuthorization(profile: profile)
                deviceChallenge = challenge
                UIPasteboard.general.string = challenge.userCode
                authIsError = false
                authMessage = "已复制验证码 \(challenge.userCode)，请在打开的页面中确认授权..."

                let target = challenge.verificationURIComplete ?? challenge.verificationURI
                if let url = URL(string: target) {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                }

                let tokenSet = try await OAuthService.shared.pollDeviceToken(profile: profile, challenge: challenge)
                deviceChallenge = nil
                refreshTokenStatusLabel()
                authIsError = false
                authMessage = "设备码授权成功！（\(tokenSet.statusSummary)）"
            } catch is CancellationError {
                // ignore
            } catch {
                authIsError = true
                authMessage = error.localizedDescription
            }
            isAuthenticating = false
        }
    }

    private func fetchModelsAction() {
        commitPendingHeaderDraft()
        persistSecrets()
        isFetchingModels = true
        authMessage = nil
        Task {
            do {
                let models = try await OpenAIClient.shared.fetchModels(profile: profile)
                fetchedModels = models
                if models.isEmpty {
                    authIsError = true
                    authMessage = "该接口返回的模型列表为空，请手动填写模型名称。"
                } else {
                    showModelPicker = true
                }
            } catch {
                authIsError = true
                authMessage = "拉取模型失败：\(error.localizedDescription)"
            }
            isFetchingModels = false
        }
    }

    private func testConnectionAction() {
        commitPendingHeaderDraft()
        persistSecrets()
        isTesting = true
        testResult = nil
        Task {
            do {
                let res = try await OpenAIClient.shared.testConnection(profile: profile)
                testResult = res
            } catch {
                testResult = "测试失败：\(error.localizedDescription)"
            }
            isTesting = false
        }
    }
}
