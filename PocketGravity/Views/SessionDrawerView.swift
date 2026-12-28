import SwiftUI

struct SessionDrawerView: View {
    @ObservedObject var engine: AgentEngine
    @Environment(\.presentationMode) private var presentationMode

    @State private var searchText = ""
    @State private var shareMarkdown: String?
    @State private var showShareSheet = false

    private var filteredSessions: [ConversationSession] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return engine.sessions }
        return engine.sessions.filter {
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
                            Image(systemName: "plus.circle.fill")
                                .foregroundColor(PGTheme.accentIndigo)
                            Text("新建 Agent 会话")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(PGTheme.accentIndigo)
                        }
                    }

                    Button(action: {
                        shareMarkdown = engine.exportActiveSessionMarkdown()
                        showShareSheet = true
                    }) {
                        HStack(spacing: 10) {
                            Image(systemName: "square.and.arrow.up")
                                .foregroundColor(PGTheme.accentCyan)
                            Text("导出当前对话为 Markdown")
                                .font(.system(size: 15))
                                .foregroundColor(PGTheme.primaryText)
                        }
                    }
                }

                Section(header: Text("历史会话 (\(filteredSessions.count))")) {
                    ForEach(filteredSessions) { session in
                        Button(action: {
                            engine.selectSession(session.id)
                            presentationMode.wrappedValue.dismiss()
                        }) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: session.mode.iconName)
                                    .font(.system(size: 14))
                                    .foregroundColor(session.id == engine.activeSessionID ? PGTheme.accentCyan : PGTheme.secondaryText)
                                    .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(session.title)
                                            .font(.system(size: 15, weight: session.id == engine.activeSessionID ? .bold : .medium))
                                            .foregroundColor(PGTheme.primaryText)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(session.workspaceName)
                                            .font(.system(size: 10, weight: .medium))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(PGTheme.elevatedSurface)
                                            .cornerRadius(4)
                                            .foregroundColor(PGTheme.secondaryText)
                                    }

                                    Text(session.previewText)
                                        .font(.caption)
                                        .foregroundColor(PGTheme.secondaryText)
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
