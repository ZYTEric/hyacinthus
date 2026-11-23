import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @State private var showLogin = false
    @State private var showSwitch = false
    @State private var alertMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("设置")
                        .font(.system(size: 22, weight: .bold))
                        .padding(.top, 8)

                    SectionTitle(text: "账号")
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(app.active?.display ?? "未登录")
                                .font(.system(size: 17, weight: .semibold))
                            Text(accountDetail)
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.onSurfaceVariant)
                            HStack(spacing: 10) {
                                Button("扫码登录") { showLogin = true }
                                    .buttonStyle(FilledButtonStyle())
                                Button("切换账号") { showSwitch = true }
                                    .buttonStyle(TonalButtonStyle())
                                    .disabled(app.accounts.count <= 1)
                                Button("退出登录") { logout() }
                                    .buttonStyle(TonalButtonStyle())
                            }
                            .padding(.top, 4)
                        }
                    }

                    SectionTitle(text: "服务器")
                    Card {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(app.site)
                                .font(.system(size: 14, design: .monospaced))
                            Text("当前固定使用雨课堂官方节点")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.onSurfaceVariant)
                        }
                    }

                    SectionTitle(text: "存储")
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("课件图片保留 12 小时，最多约 5 份课件。")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.onSurfaceVariant)
                            Button("清空课件缓存") {
                                Task {
                                    await SlideCache.shared.clear()
                                    await PresentationCache.shared.clear()
                                    alertMessage = "课件缓存已清空"
                                }
                            }
                            .buttonStyle(TonalButtonStyle())
                        }
                    }

                    SectionTitle(text: "网页")
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("官方网页仅用于查看原始页面，日常功能都在本应用内。")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.onSurfaceVariant)
                            Link("打开雨课堂网页", destination: URL(string: "https://www.yuketang.cn/web")!)
                                .font(.system(size: 14, weight: .medium))
                        }
                    }

                    SectionTitle(text: "关于")
                    Card {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("风信子 1.0.1（2）")
                                .font(.system(size: 14, weight: .medium))
                            Text("雨课堂学生端 · iOS/iPadOS")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.onSurfaceVariant)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .background(Theme.background)
            .sheet(isPresented: $showLogin) {
                LoginView { account in
                    app.save(account)
                    showLogin = false
                    alertMessage = "登录成功：\(account.display)"
                }
            }
            .confirmationDialog("切换账号", isPresented: $showSwitch, titleVisibility: .visible) {
                ForEach(app.accounts) { account in
                    Button(account.uid == app.activeUID ? "\(account.display)（当前）" : account.display) {
                        app.activate(account.uid)
                        alertMessage = "已切换到 \(account.display)"
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private var accountDetail: String {
        guard let account = app.active else {
            return "扫码登录后可使用签到、实时课堂与答题"
        }
        let school = account.school.isEmpty ? "未绑定学校" : account.school
        let count = app.accounts.count > 1 ? " · 本机 \(app.accounts.count) 个账号" : ""
        return "\(school) · \(account.uid)\(count)"
    }

    private func logout() {
        guard app.active != nil else { return }
        app.removeActive()
        if let next = app.active {
            alertMessage = "已切换到 \(next.display)"
        } else {
            alertMessage = "已退出登录"
        }
    }
}
