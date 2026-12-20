import SwiftUI

struct RootView: View {
    @StateObject private var app = AppState()
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0
    @State private var showReauth = false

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
            while !Task.isCancelled {
                await app.checkCookieHealth()
                do {
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                } catch {
                    break
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                AutoSignManager.shared.willEnterForeground()
                Task {
                    do {
                        try await Task.sleep(nanoseconds: 1_500_000_000)
                    } catch {
                        return
                    }
                    await app.checkCookieHealth()
                }
            case .background:
                AutoSignManager.shared.didEnterBackground()
            default:
                break
            }
        }
        .alert("云端共享登录已失效", isPresented: Binding(
            get: { app.cookieAlert != nil },
            set: { shown in
                if !shown {
                    // 延后清理，确保按钮动作执行时还能读到当前提醒。
                    Task { @MainActor in app.dismissCookieAlert() }
                }
            }
        )) {
            Button("重新登录") {
                guard let alert = app.cookieAlert else { return }
                let uid = alert.uid
                app.dismissCookieAlert()
                if app.accounts.contains(where: { $0.uid == uid }) {
                    app.activate(uid)
                }
                showReauth = true
            }
            Button("知道了", role: .cancel) {
                app.dismissCookieAlert()
            }
        } message: {
            Text(app.cookieAlert?.message ?? "")
        }
        .sheet(isPresented: $showReauth) {
            LoginView { account in
                app.save(account)
                showReauth = false
            }
        }
    }
}
