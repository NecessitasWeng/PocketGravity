import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SkillsView: View {
    @ObservedObject var engine: AgentEngine
    var onOpenSettings: (() -> Void)? = nil

    @State private var showFileImportPicker = false
    @State private var showFolderImportPicker = false
    @State private var showURLImportSheet = false
    @State private var showPasteImportSheet = false
    @State private var editingSkill: AgentSkill?

    @State private var remoteURLText = ""
    @State private var isDownloadingURL = false
    @State private var pasteName = ""
    @State private var pasteMarkdown = ""
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false

    var body: some View {
        NavigationView {
            List {
                // Antigravity SKILL.md Integration Banner
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "puzzlepiece.extension.fill")
                                .font(.title3)
                                .foregroundStyle(PGTheme.brandGradient)
                            Text("兼容标准 SKILL.md 生态")
                                .font(.system(size: 16, weight: .bold))
                        }

                        Text("支持直接导入你现有的 Antigravity / Claude Code 技能（含 YAML Frontmatter 与附带 references/ 文档）。你也可以在「文件 App → 我的 iPhone → PocketGravity → Skills」直接拖入整个技能文件夹后点刷新。")
                            .font(.caption)
                            .foregroundColor(PGTheme.secondaryText)

                        HStack(spacing: 10) {
                            Button(action: {
                                engine.rescanSkills()
                                showFeedback("已完成本地 Skills 目录扫描（共 \(engine.skills.count) 个）", isError: false)
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.clockwise")
                                    Text("扫描本地目录")
                                }
                                .font(.system(size: 12.5, weight: .semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(PGTheme.accentIndigo.opacity(0.15))
                                .foregroundColor(PGTheme.accentIndigo)
                                .cornerRadius(8)
                            }
                            .buttonStyle(.plain)

                            Button(action: { showURLImportSheet = true }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "link.badge.plus")
                                    Text("GitHub/URL 导入")
                                }
                                .font(.system(size: 12.5, weight: .semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(PGTheme.accentCyan.opacity(0.15))
                                .foregroundColor(PGTheme.accentCyan)
                                .cornerRadius(8)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)
                    }
                    .padding(.vertical, 4)
                }

                if let msg = feedbackMessage {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundColor(feedbackIsError ? PGTheme.accentRose : PGTheme.accentEmerald)
                            Text(msg)
                                .font(.caption)
                                .foregroundColor(feedbackIsError ? PGTheme.accentRose : PGTheme.accentEmerald)
                        }
                    }
                }

                // Installed Skills List
                Section(header: Text("已接入技能 (\(engine.skills.filter { $0.isEnabled }.count)/\(engine.skills.count) 已启用)")) {
                    ForEach(engine.skills) { skill in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(skill.name)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(PGTheme.primaryText)
                                    if skill.alwaysInjectFullBody {
                                        Text("始终内联")
                                            .font(.system(size: 10, weight: .bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(PGTheme.accentAmber.opacity(0.18))
                                            .foregroundColor(PGTheme.accentAmber)
                                            .cornerRadius(4)
                                    }
                                }

                                Text(skill.summary)
                                    .font(.caption)
                                    .foregroundColor(PGTheme.secondaryText)
                                    .lineLimit(2)

                                HStack(spacing: 8) {
                                    Text(skill.effectiveSlug)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(PGTheme.accentIndigo)
                                    if !skill.referenceFiles.isEmpty {
                                        Text("· \(skill.referenceFiles.count) 个参考文件")
                                            .font(.system(size: 10.5))
                                            .foregroundColor(PGTheme.accentCyan)
                                    }
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                editingSkill = skill
                            }

                            Spacer()

                            Toggle("", isOn: Binding(
                                get: { skill.isEnabled },
                                set: { _ in engine.toggleSkill(skill.id) }
                            ))
                            .labelsHidden()
                        }
                        .padding(.vertical, 4)
                    }
                    .onDelete { offsets in
                        let toDelete = offsets.map { engine.skills[$0] }
                        for skill in toDelete {
                            engine.deleteSkill(skill)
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
                engine.rescanSkills()
            }
            .navigationTitle("Skills 技能")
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
                        Button(action: { showFileImportPicker = true }) {
                            Label("导入 SKILL.md 文件", systemImage: "doc.badge.plus")
                        }
                        Button(action: { showFolderImportPicker = true }) {
                            Label("导入整个 Skill 文件夹（含参考文件）", systemImage: "folder.badge.plus")
                        }
                        Button(action: {
                            remoteURLText = ""
                            showURLImportSheet = true
                        }) {
                            Label("从 GitHub / 网址拉取 SKILL.md", systemImage: "globe")
                        }
                        Button(action: {
                            pasteName = ""
                            pasteMarkdown = ""
                            showPasteImportSheet = true
                        }) {
                            Label("粘贴 SKILL.md 或新建技能", systemImage: "doc.on.clipboard")
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 18))
                    }
                }
            }
            .sheet(isPresented: $showFileImportPicker) {
                DocumentImportPicker(contentTypes: [.plainText, .text, .item]) { url in
                    do {
                        let imported = try engine.importSkill(fromFileURL: url)
                        showFeedback("已成功导入技能「\(imported.name)」", isError: false)
                    } catch {
                        showFeedback("导入失败：\(error.localizedDescription)", isError: true)
                    }
                }
            }
            .sheet(isPresented: $showFolderImportPicker) {
                DocumentImportPicker(contentTypes: [.folder]) { url in
                    do {
                        let imported = try engine.importSkill(fromFileURL: url)
                        showFeedback("已成功导入技能目录「\(imported.name)」（附带 \(imported.referenceFiles.count) 个参考文件）", isError: false)
                    } catch {
                        showFeedback("导入目录失败：\(error.localizedDescription)", isError: true)
                    }
                }
            }
            .sheet(isPresented: $showURLImportSheet) {
                urlImportSheet
            }
            .sheet(isPresented: $showPasteImportSheet) {
                pasteImportSheet
            }
            .sheet(item: $editingSkill) { skill in
                SkillEditorSheet(skill: skill) { updated in
                    engine.saveSkill(updated)
                    showFeedback("已更新技能「\(updated.name)」并同步至 SKILL.md", isError: false)
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            engine.rescanSkills()
        }
    }

    // MARK: - Import Sheets

    private var urlImportSheet: some View {
        NavigationView {
            Form {
                Section(header: Text("SKILL.md 链接"), footer: Text("支持直接粘贴 GitHub 页面链接（自动转换 raw 地址）或任意直链。")) {
                    TextField("https://github.com/.../SKILL.md", text: $remoteURLText)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }

                Section {
                    Button(action: {
                        Task {
                            isDownloadingURL = true
                            do {
                                let imported = try await engine.importSkill(fromRemoteURL: remoteURLText)
                                isDownloadingURL = false
                                showURLImportSheet = false
                                showFeedback("已从远程导入技能「\(imported.name)」", isError: false)
                            } catch {
                                isDownloadingURL = false
                                showFeedback("拉取失败：\(error.localizedDescription)", isError: true)
                                showURLImportSheet = false
                            }
                        }
                    }) {
                        HStack {
                            Spacer()
                            if isDownloadingURL {
                                ProgressView().padding(.trailing, 6)
                            }
                            Text(isDownloadingURL ? "正在拉取..." : "立即导入 SKILL.md")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                        }
                    }
                    .disabled(isDownloadingURL || remoteURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("从链接导入 Skill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { showURLImportSheet = false }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var pasteImportSheet: some View {
        NavigationView {
            Form {
                Section(header: Text("备用名称（若 YAML Frontmatter 已含 name 则自动优先使用）")) {
                    TextField("例如：my-workflow-skill", text: $pasteName)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }

                Section(header: Text("SKILL.md 原文")) {
                    TextEditor(text: $pasteMarkdown)
                        .frame(minHeight: 260)
                        .font(.system(size: 13, design: .monospaced))
                }

                Section {
                    Button(action: {
                        if let clip = UIPasteboard.general.string, !clip.isEmpty {
                            pasteMarkdown = clip
                        }
                    }) {
                        Label("从剪贴板粘贴内容", systemImage: "doc.on.clipboard")
                    }
                }
            }
            .navigationTitle("粘贴 / 新建 SKILL.md")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { showPasteImportSheet = false }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        do {
                            let imported = try engine.importSkill(
                                fromMarkdown: pasteMarkdown,
                                fallbackName: pasteName.isEmpty ? "custom-skill" : pasteName
                            )
                            showPasteImportSheet = false
                            showFeedback("已保存技能「\(imported.name)」", isError: false)
                        } catch {
                            showFeedback(error.localizedDescription, isError: true)
                            showPasteImportSheet = false
                        }
                    }
                    .disabled(pasteMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func showFeedback(_ text: String, isError: Bool) {
        feedbackMessage = text
        feedbackIsError = isError
    }
}

// MARK: - Skill Detail & Editor Sheet

private struct SkillEditorSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    @State var skill: AgentSkill
    let onSave: (AgentSkill) -> Void

    @State private var showShare = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("基本信息")) {
                    TextField("技能名称", text: $skill.name)
                    TextField("目录标识 (slug)", text: $skill.slug)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("触发条件与一句话描述 (description)", text: $skill.summary)
                }

                Section(header: Text("加载策略"), footer: Text("默认采用 Antigravity 渐进式披露（系统提示仅列名称+描述，Agent 命中时自动调用 read_skill 加载全文以节省 Token）。开启「始终内联」会直接注入每轮系统提示。")) {
                    Toggle("启用该技能", isOn: $skill.isEnabled)
                    Toggle("始终内联完整正文（Pin）", isOn: $skill.alwaysInjectFullBody)
                }

                if !skill.referenceFiles.isEmpty {
                    Section(header: Text("附带参考文件（Agent 可用 read_skill 读取）")) {
                        ForEach(skill.referenceFiles, id: \.self) { ref in
                            HStack(spacing: 8) {
                                Image(systemName: "doc.text")
                                    .foregroundColor(PGTheme.accentCyan)
                                Text(ref)
                                    .font(.system(size: 13, design: .monospaced))
                            }
                        }
                    }
                }

                Section(header: Text("SKILL.md 正文指令")) {
                    TextEditor(text: $skill.instructions)
                        .frame(minHeight: 240)
                        .font(.system(size: 13, design: .monospaced))
                }
            }
            .navigationTitle("编辑技能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button(action: { showShare = true }) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Button("保存") {
                        onSave(skill)
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .sheet(isPresented: $showShare) {
                ShareSheetView(items: [SkillManager.shared.exportSkillMarkdown(skill)])
            }
        }
        .navigationViewStyle(.stack)
    }
}
