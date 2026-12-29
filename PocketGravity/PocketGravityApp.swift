import SwiftUI
import UIKit

enum RootSection: Hashable {
    case home
    case overview
    case skills
    case workspaces
}

@main
struct PocketGravityApp: App {
    @StateObject private var engine = AgentEngine()

    init() {
        UIScrollView.appearance().keyboardDismissMode = .interactive
    }

    var body: some Scene {
        WindowGroup {
            PocketGravityRootView(engine: engine)
        }
    }
}

/// Kettu-inspired root navigation shell (100% iOS 15.0+ native):
/// - 4 clean root hubs with a floating frosted 4-icon glass dock + detached circular Compose button
/// - Above-dock translucent warm-ringed Needs-You bar when an Agent waits for confirmation/answer
/// - Opening any session pushes full-screen over the dock, hiding the bottom bar completely
private enum RootModal: String, Identifiable {
    case settings
    case usage
    case search
    var id: String { rawValue }
}

private struct PocketGravityRootView: View {
    @ObservedObject var engine: AgentEngine

    @State private var selectedSection: RootSection = .home
    @State private var isSessionOpen: Bool = false
    @State private var activeModal: RootModal? = nil
    @Namespace private var dockNamespace

    var body: some View {
        ZStack {
            // Root 4-section content
            Group {
                switch selectedSection {
                case .home:
                    HomeView(
                        engine: engine,
                        onOpenSession: openSession,
                        onCreateSession: createAndOpenSession,
                        onOpenSettings: { activeModal = .settings },
                        onOpenUsage: { activeModal = .usage },
                        onOpenSearch: { activeModal = .search },
                        onOpenOverview: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                selectedSection = .overview
                            }
                        }
                    )

                case .overview:
                    OverviewView(
                        engine: engine,
                        onOpenSession: openSession,
                        onOpenSettings: { activeModal = .settings },
                        onOpenSearch: { activeModal = .search }
                    )

                case .skills:
                    SkillsView(engine: engine, onOpenSettings: { activeModal = .settings })

                case .workspaces:
                    WorkspaceExplorerView(engine: engine, onOpenSettings: { activeModal = .settings })
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PGTheme.canvasBackground.ignoresSafeArea())

            // Floating Kettu Bottom Dock + Above-Dock "Needs You" Capsule (hidden inside a Session!)
            if !isSessionOpen {
                VStack(spacing: 10) {
                    Spacer()

                    if engine.needsUserAttentionCount > 0 || engine.isRunning {
                        aboveDockStatusBar
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    floatingGlassDock
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                .transition(.opacity)
            }

            // Full-Screen Session Thread (covers bottom dock completely)
            if isSessionOpen {
                ChatView(
                    engine: engine,
                    onBack: {
                        dismissKeyboard()
                        withAnimation(.easeInOut(duration: 0.24)) {
                            isSessionOpen = false
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PGTheme.canvasBackground.ignoresSafeArea())
                .transition(.move(edge: .trailing))
                .zIndex(10)
            }
        }
        .accentColor(PGTheme.controlBlue)
        .sheet(item: $activeModal) { modal in
            switch modal {
            case .settings:
                SettingsView(engine: engine, onDismiss: { activeModal = nil })
            case .usage:
                NavigationView {
                    UsageView()
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button("完成") { activeModal = nil }
                            }
                        }
                }
                .navigationViewStyle(.stack)
            case .search:
                GlobalSearchSheet(engine: engine) { sessionID in
                    openSession(sessionID)
                }
            }
        }
        .onOpenURL { url in
            if url.scheme?.lowercased() == "pocketgravity" {
                if url.host?.lowercased() == "skills" {
                    engine.rescanSkills()
                    isSessionOpen = false
                    selectedSection = .skills
                }
            }
        }
    }

    private func openSession(_ id: UUID) {
        engine.selectSession(id)
        withAnimation(.easeInOut(duration: 0.24)) {
            isSessionOpen = true
        }
    }

    private func createAndOpenSession(_ workspace: String?) {
        engine.createNewSession(workspace: workspace)
        withAnimation(.easeInOut(duration: 0.24)) {
            isSessionOpen = true
        }
    }

    // MARK: - Above-Dock Warm-Ringed "Needs You / Running" Bar (Exact Kettu Pattern)

    private var aboveDockStatusBar: some View {
        let isAttention = engine.needsUserAttentionCount > 0
        return Button(action: {
            openSession(engine.activeSessionID)
        }) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    Image(systemName: isAttention ? "sparkle" : "sun.max.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(PGTheme.foxOrange)
                    if isAttention {
                        Image(systemName: "sparkle")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(PGTheme.attentionDot.opacity(0.8))
                    }
                }
                .padding(.leading, 2)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(isAttention ? "\(engine.needsUserAttentionCount) 待你确认" : "Agent 运行中")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(PGTheme.primaryText)
                        .lineLimit(1)
                    Text(isAttention
                         ? engine.needsUserAttentionSummary
                         : (engine.liveFocusText.isEmpty ? engine.activeSession.title : engine.liveFocusText))
                        .font(.system(size: 12))
                        .foregroundColor(PGTheme.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.up")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(PGTheme.tertiaryText)
                    .padding(.trailing, 2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                Capsule()
                    .fill(isAttention ? PGTheme.attentionTint.opacity(0.82) : PGTheme.cardBackground.opacity(0.85))
            )
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(isAttention ? PGTheme.attentionRing : PGTheme.hairlineBorder, lineWidth: isAttention ? 1.1 : 0.7)
            )
            .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Floating Frosted 4-Icon Capsule + Detached Circular Compose Button

    private var floatingGlassDock: some View {
        HStack(spacing: 12) {
            // 4-Icon Glass Capsule
            HStack(spacing: 2) {
                dockItem(.home, icon: "house", activeIcon: "house.fill", hasDot: false)
                dockItem(.overview, icon: "square.grid.2x2", activeIcon: "square.grid.2x2.fill", hasDot: engine.needsUserAttentionCount > 0)
                dockItem(.skills, icon: "puzzlepiece.extension", activeIcon: "puzzlepiece.extension.fill", hasDot: false)
                dockItem(.workspaces, icon: "folder", activeIcon: "folder.fill", hasDot: false)
            }
            .padding(4)
            .frame(height: 52)
            .background(
                Capsule()
                    .fill(PGTheme.cardBackground.opacity(0.76))
            )
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(PGTheme.hairlineBorder, lineWidth: 0.7)
            )
            .shadow(color: Color.black.opacity(0.16), radius: 14, x: 0, y: 6)

            // Detached Circular Compose Button (Kettu Signature)
            Button(action: {
                createAndOpenSession(nil)
            }) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(PGTheme.primaryText)
                    .frame(width: 52, height: 52)
                    .background(
                        Circle()
                            .fill(PGTheme.cardBackground.opacity(0.76))
                    )
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(
                        Circle()
                            .stroke(PGTheme.hairlineBorder, lineWidth: 0.7)
                    )
                    .shadow(color: Color.black.opacity(0.16), radius: 14, x: 0, y: 6)
            }
            .buttonStyle(.plain)
        }
    }

    private func dockItem(_ section: RootSection, icon: String, activeIcon: String, hasDot: Bool) -> some View {
        let isSelected = selectedSection == section
        return Button(action: {
            withAnimation(.easeInOut(duration: 0.2)) {
                selectedSection = section
            }
        }) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: isSelected ? activeIcon : icon)
                    .font(.system(size: 18, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? PGTheme.primaryText : PGTheme.secondaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                        Group {
                            if isSelected {
                                Capsule()
                                    .fill(PGTheme.selectedFill)
                                    .matchedGeometryEffect(id: "dockSelection", in: dockNamespace)
                            }
                        }
                    )
                    .contentShape(Rectangle())

                if hasDot {
                    Circle()
                        .fill(PGTheme.attentionDot)
                        .frame(width: 7, height: 7)
                        .offset(x: -14, y: 9)
                }
            }
        }
        .buttonStyle(.plain)
    }
}
