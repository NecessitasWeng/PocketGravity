import SwiftUI

struct SessionDrawerView: View {
    @ObservedObject var engine: AgentEngine
    @Environment(\.presentationMode) private var presentationMode

    @State private var searchText = ""
    @State private var shareMarkdown: String?
    @State private var showShareSheet = false

    private var filteredSessions: [ConversationSession] {
        let sorted = engine.sessions.sorted { $0.updatedAt > $1.updatedAt }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return sorted }
        return sorted.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.previewText.localizedCaseInsensitiveContains(q)
                || $0.workspaceName.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    Button(action: {
                        engine.createNewSession()
                        presentationMode.wrappedValue.dismiss()
                    }) {
                        HStack(spacing: 10) {
                            Image(systemName: "square.and.pencil")
                                .foregroundColor(PGTheme.controlBlue)
                            Text("新建 Agent 会话")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(PGTheme.controlBlue)
                        }
                    }

                    Button(action: {
                        shareMarkdown = engine.exportActiveSessionMarkdown()
                        showShareSheet = true
                    }) {
                        HStack(spacing: 10) {
                            Image(systemName: "square.and.arrow.up")
                                .foregroundColor(PGTheme.secondaryText)
                            Text("导出当前对话为 Markdown")
                                .font(.system(size: 15))
                                .foregroundColor(PGTheme.primaryText)
                        }
                    }
                }

                Section(header: Text("历史会话 (\(filteredSessions.count))")) {
                    ForEach(filteredSessions) { session in
                        let rt = engine.runtime(for: session.id)
                        let draft = engine.draft(for: session.id)
                        let hasDraft = !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty
                        let isWaiting = rt.pendingApproval != nil || rt.pendingQuestion != nil

                        Button(action: {
                            engine.selectSession(session.id)
                            presentationMode.wrappedValue.dismiss()
                        }) {
                            HStack(alignment: .top, spacing: 10) {
                                Group {
                                    if isWaiting {
                                        Circle().fill(PGTheme.attentionDot).frame(width: 8, height: 8)
                                    } else if rt.isRunning {
                                        ProgressView().scaleEffect(0.62)
                                    } else if rt.bannerError?.isEmpty == false {
                                        Circle().fill(PGTheme.dangerStrong).frame(width: 8, height: 8)
                                    } else {
                                        Image(systemName: session.mode.iconName)
                                            .font(.system(size: 13))
                                            .foregroundColor(session.id == engine.activeSessionID ? PGTheme.controlBlue : PGTheme.tertiaryText)
                                    }
                                }
                                .frame(width: 16, height: 16)
                                .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(session.title)
                                            .font(.system(size: 15, weight: session.id == engine.activeSessionID ? .semibold : .regular))
                                            .foregroundColor(PGTheme.primaryText)
                                            .lineLimit(1)

                                        if !rt.queuedPrompts.isEmpty {
                                            Text("队列 \(rt.queuedPrompts.count)")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundColor(PGTheme.controlBlue)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(PGTheme.primaryButtonBg)
                                                .clipShape(Capsule())
                                        } else if hasDraft {
                                            Text("草稿")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundColor(PGTheme.accentAmber)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(PGTheme.warningTint)
                                                .clipShape(Capsule())
                                        }

                                        Spacer()

                                        Text(session.workspaceName)
                                            .font(.system(size: 10.5, weight: .medium))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(PGTheme.elevatedSurface)
                                            .cornerRadius(5)
                                            .foregroundColor(PGTheme.secondaryText)
                                    }

                                    Text(isWaiting
                                         ? (rt.pendingApproval?.displayTitle ?? rt.pendingQuestion?.question ?? "等待你确认")
                                         : (rt.isRunning ? (rt.liveFocusText.isEmpty ? "正在执行..." : rt.liveFocusText) : session.previewText))
                                        .font(.caption)
                                        .foregroundColor(isWaiting ? PGTheme.attentionText : PGTheme.secondaryText)
                                        .lineLimit(2)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { filteredSessions[$0].id }
                        for id in ids {
                            engine.deleteSession(id)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: "搜索历史会话")
            .navigationTitle("会话记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let md = shareMarkdown {
                    ShareSheetView(items: [md])
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
