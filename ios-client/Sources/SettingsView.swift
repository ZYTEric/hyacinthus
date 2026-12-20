import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @State private var showLogin = false
    @State private var showSwitch = false
    @State private var alertMessage: String?
    @State private var autoSign = false
    @State private var patrolSign = false
    @State private var signDelay = SignPrefs.defaultDelay
    @State private var signNotice = ""
    @State private var showAutoSignRisk = false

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

                    SectionTitle(text: "课堂签到")
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("自动签到", isOn: Binding(
                                get: { autoSign },
                                set: { setAutoSign($0) }
                            ))
                            .disabled(app.active == nil)
                            Text("检测到正在上课的课堂后，按设定的延迟在本机自动签到；"
                                 + "页面挂起或退到后台也会继续执行。默认关闭，需同时开启巡课签到。")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.onSurfaceVariant)

                            Toggle("巡课签到", isOn: Binding(
                                get: { patrolSign },
                                set: { setPatrolSign($0) }
                            ))
                            .disabled(app.active == nil || !autoSign)
                            Text("允许用「巡课」入口签到，不需要扫码。教师端名单会标成「巡课」，"
                                 + "关闭后自动签到不会执行。")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.onSurfaceVariant)

                            HStack {
                                Text("签到延迟")
                                    .font(.system(size: 15))
                                Spacer()
                                Picker("签到延迟", selection: Binding(
                                    get: { signDelay },
                                    set: { setSignDelay($0) }
                                )) {
                                    ForEach(SignPrefs.delayOptions, id: \.self) { seconds in
                                        Text("\(seconds) 秒\(delayNote(seconds))").tag(seconds)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .disabled(!(autoSign && patrolSign))
                            }
                            Text("当前延迟 \(signDelay) 秒\(delaySuffix)")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.onSurfaceVariant)

                            if !signNotice.isEmpty {
                                Text(signNotice)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.onSurfaceVariant)
                            }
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
                        VStack(alignment: .leading, spacing: 6) {
                            Text("风信子 1.1.3-preview（6）")
                                .font(.system(size: 14, weight: .medium))
                            Text("单机版（AGPL-3.0）\n"
                                 + "所有数据与签到均在本机完成，不连接任何第三方服务。")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.onSurfaceVariant)
                            Text("第三方组件：Apple 系统框架（AVFoundation 等）。\n"
                                 + "图标：Rednotes Moonlight。\n"
                                 + "雨课堂为学堂在线旗下产品，本项目与其无隶属关系。")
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
            .sheet(isPresented: $showSwitch) {
                AccountSwitchSheet()
                    .environmentObject(app)
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .alert("确认开启自动签到", isPresented: $showAutoSignRisk) {
                Button("取消", role: .cancel) { refreshSign() }
                Button("同意并开启") { confirmAutoSign() }
            } message: {
                Text("开启后，本机检测到正在进行的课堂时，会按设定延迟以「巡课」入口自动签到。\n\n"
                     + "· 教师端考勤名单会把记录标为「巡课」，与扫码签到不同；\n"
                     + "· 自动签到可能因网络、课堂状态或风控失败，不保证成功；\n"
                     + "· 本机会保持自动签到任务运行，页面挂起、锁屏或退到后台仍会尽可能执行；\n"
                     + "· 每节课每个账号只尝试一次，延迟越短写入越早。\n\n"
                     + "请确认你了解并接受上述影响。")
            }
            .onAppear {
                refreshSign()
            }
            .onChange(of: app.activeUID) { _, _ in
                refreshSign()
                signNotice = ""
            }
        }
    }

    // MARK: - 课堂签到

    private func refreshSign() {
        guard let uid = app.active?.uid else {
            autoSign = false
            patrolSign = false
            signDelay = SignPrefs.defaultDelay
            return
        }
        let auto = SignPrefs.auto(uid)
        autoSign = auto
        patrolSign = auto && SignPrefs.patrol(uid)
        signDelay = SignPrefs.delay(uid)
    }

    private func setAutoSign(_ enabled: Bool) {
        guard let account = app.active else {
            refreshSign()
            return
        }
        let uid = account.uid
        if enabled && !SignPrefs.acknowledged(uid) {
            // 首次开启先恢复开关显示，等用户在弹窗里明确同意后再落地。
            refreshSign()
            showAutoSignRisk = true
            return
        }
        applyAutoSign(uid: uid, enabled: enabled)
    }

    private func confirmAutoSign() {
        guard let uid = app.active?.uid else { return }
        SignPrefs.setAcknowledged(uid, true)
        applyAutoSign(uid: uid, enabled: true)
    }

    private func applyAutoSign(uid: String, enabled: Bool) {
        SignPrefs.setAuto(uid, enabled)
        if !enabled { SignPrefs.setPatrol(uid, false) }
        refreshSign()
        AutoSignManager.shared.sync()
        signNotice = enabled ? "已开启自动签到，延迟 \(SignPrefs.delay(uid)) 秒" : "已关闭自动签到"
    }

    private func setPatrolSign(_ enabled: Bool) {
        guard let uid = app.active?.uid else {
            refreshSign()
            return
        }
        if enabled && !SignPrefs.auto(uid) {
            signNotice = "请先开启自动签到"
            refreshSign()
            return
        }
        SignPrefs.setPatrol(uid, enabled)
        refreshSign()
        AutoSignManager.shared.sync()
        signNotice = enabled ? "自动签到时将使用巡课入口" : "自动签到已停用巡课入口"
    }

    private func setSignDelay(_ seconds: Int) {
        guard let uid = app.active?.uid else { return }
        guard SignPrefs.auto(uid), SignPrefs.patrol(uid) else {
            signNotice = "请先开启自动签到与巡课签到"
            return
        }
        SignPrefs.setDelay(uid, seconds)
        refreshSign()
        signNotice = "签到延迟已设为 \(SignPrefs.delay(uid)) 秒"
    }

    private func delayNote(_ seconds: Int) -> String {
        switch seconds {
        case 25: return "（最早）"
        case 30: return "（推荐）"
        case 90: return "（最稳）"
        default: return ""
        }
    }

    private var delaySuffix: String {
        if autoSign && patrolSign { return "" }
        return autoSign ? "（巡课签到未开启，不会执行）" : "（自动签到已关闭）"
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

/// 账号切换面板：iPad 上不能再用 confirmationDialog（会被压成顶部一条细气泡）。
struct AccountSwitchSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(app.accounts) { account in
                    Button {
                        app.activate(account.uid)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.display)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(Theme.onSurface)
                                Text(account.uid)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Theme.onSurfaceVariant)
                            }
                            Spacer()
                            if account.uid == app.activeUID {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Theme.primary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("切换账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}
