import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceExplorerView: View {
    @ObservedObject var engine: AgentEngine
    var onOpenSettings: (() -> Void)? = nil

    @State private var showCreateWorkspaceSheet = false
    @State private var newWorkspaceName = ""
    @State private var showNewFileSheet = false
    @State private var newFileName = ""
    @State private var newFileContent = ""
    @State private var showImportPicker = false
    @State private var showMemoryEditor = false
    @State private var statusBanner: String?

    var body: some View {
        NavigationView {
            List {
                // Active Workspace Card
                Section(header: Text("当前工作区")) {
                    HStack {
                        Image(systemName: "folder.fill.badge.gearshape")
                            .font(.title3)
                            .foregroundStyle(PGTheme.brandGradient)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(engine.activeWorkspaceName)
                                .font(.system(size: 16, weight: .bold))
                            Text("文件 App → 我的 iPhone → PocketGravity → Workspaces")
                                .font(.caption2)
                                .foregroundColor(PGTheme.secondaryText)
                        }
                        Spacer()
                        Menu {
                            ForEach(engine.workspaces, id: \.self) { ws in
                                Button(action: { engine.switchWorkspace(to: ws) }) {
                                    Label(ws, systemImage: ws == engine.activeWorkspaceName ? "checkmark" : "folder")
                                }
                            }
                            Divider()
                            Button(action: {
                                newWorkspaceName = ""
                                showCreateWorkspaceSheet = true
                            }) {
                                Label("新建工作区", systemImage: "folder.badge.plus")
                            }
                        } label: {
                            Text("切换")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(PGTheme.accentIndigo.opacity(0.15))
                                .foregroundColor(PGTheme.accentIndigo)
                                .cornerRadius(8)
                        }
                    }
                    .padding(.vertical, 4)

                    Button(action: { showMemoryEditor = true }) {
                        HStack(spacing: 10) {
                            Image(systemName: "brain.head.profile")
                                .foregroundColor(PGTheme.accentCyan)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("长期记忆 (memory.md)")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(PGTheme.primaryText)
                                Text("跨对话持久化存储的个人偏好与上下文")
                                    .font(.caption)
                                    .foregroundColor(PGTheme.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(PGTheme.secondaryText)
                        }
                    }
                }

                if let msg = statusBanner {
                    Section {
                        Text(msg)
                            .font(.caption)
                            .foregroundColor(PGTheme.accentEmerald)
                    }
                }

                // Files & Artifacts
                Section(header: Text("文件与 Artifacts (\(engine.currentWorkspaceFiles.count))")) {
                    if engine.currentWorkspaceFiles.isEmpty {
                        VStack(alignment: .center, spacing: 8) {
                            Image(systemName: "tray")
                                .font(.title2)
                                .foregroundColor(PGTheme.secondaryText)
                            Text("当前工作区暂无文件")
                                .font(.subheadline)
                                .foregroundColor(PGTheme.secondaryText)
                            Text("让 Agent 执行调研写报告、生成 HTML 图表，或点击右上角导入文件。")
                                .font(.caption)
                                .foregroundColor(PGTheme.secondaryText)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                    } else {
                        ForEach(engine.currentWorkspaceFiles) { entry in
                            if entry.isDirectory {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill")
                                        .foregroundColor(PGTheme.accentAmber)
                                    Text(entry.relativePath)
                                        .font(.system(size: 14, weight: .medium))
                                    Spacer()
                                }
                            } else {
                                NavigationLink(destination: WorkspaceFileDetailView(
                                    workspace: engine.activeWorkspaceName,
                                    entry: entry,
                                    onSaved: { engine.refreshWorkspaceData() }
                                )) {
                                    HStack(spacing: 10) {
                                        fileIcon(for: entry)
                                            .font(.system(size: 18))
                                            .frame(width: 26)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.relativePath)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundColor(PGTheme.primaryText)
                                                .lineLimit(1)
                                            HStack(spacing: 6) {
                                                Text(entry.formattedSize)
                                                if entry.isHTML {
                                                    Text("· 可视化 HTML")
                                                        .foregroundColor(PGTheme.accentCyan)
                                                } else if entry.isMarkdown {
                                                    Text("· Markdown")
                                                        .foregroundColor(PGTheme.accentIndigo)
                                                }
                                            }
                                            .font(.caption2)
                                            .foregroundColor(PGTheme.secondaryText)
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                let item = engine.currentWorkspaceFiles[idx]
                                _ = try? WorkspaceManager.shared.deleteFile(
                                    workspace: engine.activeWorkspaceName,
                                    relativePath: item.relativePath,
                                    allowDirectory: item.isDirectory
                                )
                            }
                            engine.refreshWorkspaceData()
                        }
                    }
                }

                // Recoverable recent file changes for this workspace (1-tap undo)
                let wsChanges = engine.recentFileChanges.filter { $0.workspace == engine.activeWorkspaceName && !$0.undone }
                if !wsChanges.isEmpty {
                    Section(header: Text("近期修改历史（可撤销）")) {
                        ForEach(wsChanges.prefix(6)) { rec in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rec.relativePath)
                                        .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                                        .foregroundColor(PGTheme.primaryText)
                                        .lineLimit(1)
                                    Text("\(rec.toolName) · \(rec.diffSummary ?? "") · \(KettuRelativeTime.string(from: rec.timestamp))")
                                        .font(.caption2)
                                        .foregroundColor(PGTheme.secondaryText)
                                }
                                Spacer()
                                Button("撤销") {
                                    engine.undoFileChange(rec)
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(PGTheme.controlBlue)
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // Bottom clearance for the floating glass dock
                Section {
                    Color.clear
                        .frame(height: 82)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .refreshable {
                engine.refreshWorkspaceData()
            }
            .navigationTitle("工作区")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if let openSettings = onOpenSettings {
                        Button(action: openSettings) {
                            Image(systemName: "person.circle.fill")
                                .font(.system(size: 19))
                                .foregroundColor(PGTheme.primaryText)
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button(action: {
                            newFileName = ""
                            newFileContent = ""
                            showNewFileSheet = true
                        }) {
                            Label("新建文本 / Markdown 文件", systemImage: "doc.badge.plus")
                        }
                        Button(action: { showImportPicker = true }) {
                            Label("从「文件」App 导入", systemImage: "square.and.arrow.down")
                        }
                        Button(action: {
                            newWorkspaceName = ""
                            showCreateWorkspaceSheet = true
                        }) {
                            Label("新建工作区目录", systemImage: "folder.badge.plus")
                        }
                        Button(action: { engine.refreshWorkspaceData() }) {
                            Label("刷新文件列表", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 18))
                    }
                }
            }
            .sheet(isPresented: $showCreateWorkspaceSheet) {
                NavigationView {
                    Form {
                        Section(header: Text("工作区名称")) {
                            TextField("例如：Research、PythonScripts", text: $newWorkspaceName)
                        }
                    }
                    .navigationTitle("新建工作区")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button("取消") { showCreateWorkspaceSheet = false }
                        }
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("创建") {
                                engine.createWorkspace(named: newWorkspaceName)
                                showCreateWorkspaceSheet = false
                            }
                            .disabled(newWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
                .navigationViewStyle(.stack)
            }
            .sheet(isPresented: $showNewFileSheet) {
                NavigationView {
                    Form {
                        Section(header: Text("文件名（支持子目录，如 notes/todo.md）")) {
                            TextField("例如：notes.md", text: $newFileName)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        }
                        Section(header: Text("初始内容")) {
                            TextEditor(text: $newFileContent)
                                .frame(minHeight: 220)
                                .font(.system(.body, design: .monospaced))
                        }
                    }
                    .navigationTitle("新建文件")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button("取消") { showNewFileSheet = false }
                        }
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("保存") {
                                _ = try? WorkspaceManager.shared.writeFile(
                                    workspace: engine.activeWorkspaceName,
                                    relativePath: newFileName,
                                    content: newFileContent
                                )
                                engine.refreshWorkspaceData()
                                showNewFileSheet = false
                            }
                            .disabled(newFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
                .navigationViewStyle(.stack)
            }
            .sheet(isPresented: $showImportPicker) {
                DocumentImportPicker(contentTypes: [.item]) { url in
                    do {
                        let imported = try WorkspaceManager.shared.importExternalFile(from: url, toWorkspace: engine.activeWorkspaceName)
                        statusBanner = "已导入：\(imported.relativePath)"
                        engine.refreshWorkspaceData()
                    } catch {
                        statusBanner = "导入失败：\(error.localizedDescription)"
                    }
                }
            }
            .sheet(isPresented: $showMemoryEditor) {
                MemoryEditorSheet()
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            engine.refreshWorkspaceData()
        }
    }

    @ViewBuilder
    private func fileIcon(for entry: WorkspaceFileEntry) -> some View {
        if entry.isHTML {
            Image(systemName: "safari.fill").foregroundColor(PGTheme.accentCyan)
        } else if entry.isMarkdown {
            Image(systemName: "doc.richtext.fill").foregroundColor(PGTheme.accentIndigo)
        } else if ["swift", "py", "js", "ts", "json", "yml", "yaml", "sh"].contains(entry.fileExtension) {
            Image(systemName: "chevron.left.forwardslash.chevron.right").foregroundColor(PGTheme.accentEmerald)
        } else {
            Image(systemName: "doc.text.fill").foregroundColor(PGTheme.secondaryText)
        }
    }
}

// MARK: - Workspace File Viewer / HTML Previewer / Editor

struct WorkspaceFileDetailView: View {
    let workspace: String
    let entry: WorkspaceFileEntry
    let onSaved: () -> Void

    @State private var content: String = ""
    @State private var viewMode: Int = 0 // 0 = Preview, 1 = Edit Source
    @State private var showShareSheet = false
    @State private var savedToast = false

    private var supportsPreview: Bool {
        entry.isHTML || entry.isMarkdown
    }

    var body: some View {
        VStack(spacing: 0) {
            if supportsPreview {
                Picker("模式", selection: $viewMode) {
                    Text(entry.isHTML ? "交互预览" : "渲染预览").tag(0)
                    Text("源码编辑").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }

            if supportsPreview && viewMode == 0 {
                if entry.isHTML {
                    HTMLWebView(htmlContent: content, baseURL: entry.fileURL.deletingLastPathComponent())
                } else {
                    ScrollView {
                        MarkdownRendererView(text: content)
                            .padding(14)
                    }
                    .background(PGTheme.canvasBackground)
                }
            } else {
                TextEditor(text: $content)
                    .font(.system(size: 13, design: .monospaced))
                    .padding(8)
            }
        }
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(action: {
                    _ = try? WorkspaceManager.shared.writeFile(workspace: workspace, relativePath: entry.relativePath, content: content)
                    onSaved()
                    savedToast = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { savedToast = false }
                }) {
                    Text(savedToast ? "已保存" : "保存")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(savedToast ? PGTheme.accentEmerald : PGTheme.accentIndigo)
                }

                Button(action: { showShareSheet = true }) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .sheet(isPresented: $showShareSheet) {
            ShareSheetView(items: [entry.fileURL])
        }
        .onAppear {
            content = (try? String(contentsOf: entry.fileURL, encoding: .utf8)) ?? ""
            viewMode = supportsPreview ? 0 : 1
        }
    }
}

// MARK: - Persistent Memory Editor

private struct MemoryEditorSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    @State private var text: String = ""

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Text("Agent 在对话中会自动参考这里的内容，并可通过 memory_write 更新。")
                    .font(.caption)
                    .foregroundColor(PGTheme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                Divider()
                TextEditor(text: $text)
                    .font(.system(size: 14, design: .monospaced))
                    .padding(10)
            }
            .navigationTitle("长期记忆 memory.md")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        _ = try? WorkspaceManager.shared.writeMemory(text, append: false)
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .onAppear {
                text = WorkspaceManager.shared.readMemory()
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - In-Thread Quick Workspace Sheet (Opened directly from Chat Composer)

struct WorkspaceQuickSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    @ObservedObject var engine: AgentEngine
    @State private var showMemoryEditor = false

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("当前会话工作区：\(engine.activeWorkspaceName)")) {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill")
                            .foregroundColor(PGTheme.accentIndigo)
                        Text("切换工作区")
                            .font(.system(size: 14, weight: .medium))
                        Spacer()
                        Menu {
                            ForEach(engine.workspaces, id: \.self) { ws in
                                Button(action: { engine.switchWorkspace(to: ws) }) {
                                    Label(ws, systemImage: ws == engine.activeWorkspaceName ? "checkmark" : "folder")
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(engine.activeWorkspaceName)
                                    .font(.system(size: 13, weight: .semibold))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10))
                            }
                            .foregroundColor(PGTheme.accentCyan)
                        }
                    }

                    Button(action: { showMemoryEditor = true }) {
                        HStack(spacing: 10) {
                            Image(systemName: "brain.head.profile")
                                .foregroundColor(PGTheme.accentCyan)
                            Text("查看 / 编辑长期记忆 (memory.md)")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(PGTheme.primaryText)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(PGTheme.secondaryText)
                        }
                    }
                }

                Section(header: Text("文件与产物 (\(engine.currentWorkspaceFiles.count))")) {
                    if engine.currentWorkspaceFiles.isEmpty {
                        Text("当前工作区还没有文件，可直接让 Agent 生成代码、Markdown 或 HTML 看板。")
                            .font(.caption)
                            .foregroundColor(PGTheme.secondaryText)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(engine.currentWorkspaceFiles) { entry in
                            if entry.isDirectory {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill")
                                        .foregroundColor(PGTheme.accentAmber)
                                    Text(entry.relativePath)
                                        .font(.system(size: 14, weight: .medium))
                                }
                            } else {
                                NavigationLink(destination: WorkspaceFileDetailView(
                                    workspace: engine.activeWorkspaceName,
                                    entry: entry,
                                    onSaved: { engine.refreshWorkspaceData() }
                                )) {
                                    HStack(spacing: 10) {
                                        quickFileIcon(for: entry)
                                            .font(.system(size: 16))
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.relativePath)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundColor(PGTheme.primaryText)
                                                .lineLimit(1)
                                            Text(entry.formattedSize)
                                                .font(.caption2)
                                                .foregroundColor(PGTheme.secondaryText)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("工作区速览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: { engine.refreshWorkspaceData() }) {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .sheet(isPresented: $showMemoryEditor) {
                MemoryEditorSheet()
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            engine.refreshWorkspaceData()
        }
    }

    @ViewBuilder
    private func quickFileIcon(for entry: WorkspaceFileEntry) -> some View {
        if entry.isHTML {
            Image(systemName: "safari.fill").foregroundColor(PGTheme.accentCyan)
        } else if entry.isMarkdown {
            Image(systemName: "doc.richtext.fill").foregroundColor(PGTheme.accentIndigo)
        } else if ["swift", "py", "js", "ts", "json", "yml", "yaml", "sh"].contains(entry.fileExtension) {
            Image(systemName: "chevron.left.forwardslash.chevron.right").foregroundColor(PGTheme.accentEmerald)
        } else {
            Image(systemName: "doc.text.fill").foregroundColor(PGTheme.secondaryText)
        }
    }
}
