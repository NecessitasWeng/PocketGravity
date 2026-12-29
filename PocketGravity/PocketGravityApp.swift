import SwiftUI
import UIKit

@main
struct PocketGravityApp: App {
    @StateObject private var engine = AgentEngine()
    @State private var selectedTab: Int = 0

    init() {
        // Make scrolling dismiss keyboard smoothly on iOS 15+
        UIScrollView.appearance().keyboardDismissMode = .interactive
    }

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .bottom) {
                TabView(selection: $selectedTab) {
                    ChatView(engine: engine)
                        .tabItem {
                            Label("Agent", systemImage: "sparkles")
                        }
                        .tag(0)

                    WorkspaceExplorerView(engine: engine)
                        .tabItem {
                            Label("工作区", systemImage: "folder.fill")
                        }
                        .tag(1)

                    SkillsView(engine: engine)
                        .tabItem {
                            Label("Skills", systemImage: "puzzlepiece.extension.fill")
                        }
                        .tag(2)

                    SettingsView(engine: engine)
                        .tabItem {
                            Label("设置", systemImage: "gearshape.fill")
                        }
                        .tag(3)
                }
                .accentColor(PGTheme.accentIndigo)

                // Global Cross-Tab "Needs You" Floating Pill when Agent is waiting for approval/answer
                if selectedTab != 0 && engine.needsUserAttentionCount > 0 {
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedTab = 0
                        }
                    }) {
                        HStack(spacing: 8) {
                            Image(systemName: engine.pendingApproval != nil ? "shield.lefthalf.filled" : "questionmark.bubble.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(PGTheme.accentAmber)

                            Text(engine.needsUserAttentionSummary)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(PGTheme.primaryText)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            Text("去处理")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(PGTheme.warmAlertGradient)
                                .cornerRadius(999)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            Capsule()
                                .fill(PGTheme.cardBackground.opacity(0.86))
                        )
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(PGTheme.accentAmber.opacity(0.55), lineWidth: 1.2)
                        )
                        .shadow(color: Color.black.opacity(0.28), radius: 10, x: 0, y: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 58)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .onOpenURL { url in
                // Deep link support for pocketgravity://
                if url.scheme?.lowercased() == "pocketgravity" {
                    if url.host?.lowercased() == "skills" {
                        engine.rescanSkills()
                        selectedTab = 2
                    }
                }
            }
        }
    }
}
