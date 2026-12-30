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

private enum RootModal: String, Identifiable {
    case settings
    case usage
    case search
    var id: String { rawValue }
}

/// Kettu-inspired multi-session root shell (100% iOS 15.0+ native):
/// - Floating frosted 4-icon dock + detached circular Compose button
/// - Above-dock warm-ringed status bar targeting whichever exact session needs attention or is running
/// - Full-screen Session push covering the dock + search message-jump routing + storage-error & toast overlays
private struct PocketGravityRootView: View {
    @ObservedObject var engine: AgentEngine

    @State private var selectedSection: RootSection = .home
    @State private var isSessionOpen: Bool = false
    @State private var pendingScrollMessageID: UUID? = nil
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

            // Floating Kettu Bottom Dock + Above-Dock "Needs You / Running" Bar (hidden inside Session!)
            if !isSessionOpen {
                VStack(spacing: 10) {
                    Spacer()

                    if engine.globalNeedsUserAttentionCount > 0 || engine.globalIsRunning {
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
                    },
                    scrollTargetMessageID: pendingScrollMessageID,
                    onClearScrollTarget: {
                        pendingScrollMessageID = nil
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PGTheme.canvasBackground.ignoresSafeArea())
                .transition(.move(edge: .trailing))
                .zIndex(10)
            }

            // Global Storage Error Banner & Transient Feedback Toast Overlay
            VStack(spacing: 8) {
                if let storageErr = engine.storageErrorBanner, !storageErr.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "externaldrive.badge.exclamationmark")
                            .foregroundColor(PGTheme.dangerStrong)
                        Text(storageErr)
                            .font(.system(size: 12))
                            .foregroundColor(PGTheme.primaryText)
                            .lineLimit(2)
                        Spacer()
                        Button(action: { engine.retryPendingStorageWrites() }) {
                            Text("重试保存")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(PGTheme.primaryButtonInk)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(PGTheme.primaryButtonBg)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(PGTheme.dangerTint)
                    .cornerRadius(14)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(PGTheme.dangerStrong.opacity(0.35), lineWidth: 0.8)
                    )
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                }

                if let toast = engine.statusToast, !toast.isEmpty {
                    Text(toast)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(PGTheme.onInkFill)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(PGTheme.inkFill.opacity(0.92))
                        .clipShape(Capsule())
                        .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 4)
                        .padding(.top, 6)
                        .transition(.opacity)
                }

                Spacer()
            }
            .zIndex(20)
            .allowsHitTesting(engine.storageErrorBanner != nil)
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
                GlobalSearchSheet(engine: engine) { sessionID, messageID in
                    openSession(sessionID, scrollToMessageID: messageID)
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

    private func openSession(_ id: UUID, scrollToMessageID: UUID? = nil) {
        engine.selectSession(id)
        pendingScrollMessageID = scrollToMessageID
        withAnimation(.easeInOut(duration: 0.24)) {
            isSessionOpen = true
        }
    }

    private func createAndOpenSession(_ workspace: String?) {
        engine.createNewSession(workspace: workspace)
        pendingScrollMessageID = nil
        withAnimation(.easeInOut(duration: 0.24)) {
            isSessionOpen = true
        }
    }

    // MARK: - Above-Dock Warm-Ringed Status Bar (Multi-Session Targeted!)

    private var aboveDockStatusBar: some View {
        let isAttention = engine.globalNeedsUserAttentionCount > 0
        let targetID = engine.attentionSessionID ?? engine.activeRunningSessionID ?? engine.activeSessionID
        let targetSession = engine.sessions.first(where: { $0.id == targetID })
        let targetRuntime = engine.runtime(for: targetID)

        return Button(action: {
            openSession(targetID, scrollToMessageID: nil)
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
                    Text(isAttention
                         ? "\(engine.globalNeedsUserAttentionCount) 待你确认"
                         : "运行中 · \(targetSession?.title ?? "Agent")")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(PGTheme.primaryText)
                        .lineLimit(1)
                    Text(isAttention
                         ? engine.globalAttentionSummary
                         : (targetRuntime.liveFocusText.isEmpty ? "正在思考与执行工具..." : targetRuntime.liveFocusText))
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
        let overviewHasDot = engine.globalNeedsUserAttentionCount > 0 || !engine.failedSessions.isEmpty
        return HStack(spacing: 12) {
            HStack(spacing: 2) {
                dockItem(.home, icon: "house", activeIcon: "house.fill", hasDot: false)
                dockItem(.overview, icon: "square.grid.2x2", activeIcon: "square.grid.2x2.fill", hasDot: overviewHasDot)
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
