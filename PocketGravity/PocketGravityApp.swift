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
