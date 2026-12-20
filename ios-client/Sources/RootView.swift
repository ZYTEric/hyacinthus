import SwiftUI

struct RootView: View {
    @StateObject private var app = AppState()
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            LessonsView()
                .tabItem { Label("上课", systemImage: "play.rectangle") }
                .tag(0)
            CoursewareView()
                .tabItem { Label("课件", systemImage: "rectangle.stack") }
                .tag(1)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(2)
        }
        .environmentObject(app)
        .tint(Theme.primary)
        .background(Theme.background)
        .task {
            AutoSignManager.shared.bind(app)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                AutoSignManager.shared.willEnterForeground()
            case .background:
                AutoSignManager.shared.didEnterBackground()
            default:
                break
            }
        }
    }
}
