import SwiftUI

/// 密码登录：手机号/邮箱 + 密码，遇到 50046 时弹腾讯防水墙。
struct PasswordLoginView: View {
    let onLogin: (Account) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var account = ""
    @State private var password = ""
    @State private var status = ""
    @State private var busy = false
    @State private var showCaptcha = false
    @State private var ticket = ""
    @State private var rand = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                TextField("手机号或邮箱", text: $account)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    .padding(12)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                SecureField("密码", text: $password)
                    .textContentType(.password)
                    .padding(12)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                if !status.isEmpty {
                    Text(status)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.onSurfaceVariant)
                }
                Button(busy ? "登录中…" : "登录") {
                    Task { await login() }
                }
                .buttonStyle(TonalButtonStyle())
                .disabled(busy || account.isEmpty || password.isEmpty)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("密码登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
            .fullScreenCover(isPresented: $showCaptcha) {
                CaptchaSheet { value, randstr in
                    showCaptcha = false
                    guard let value, !value.isEmpty else {
                        status = "已取消安全验证"
                        return
                    }
                    ticket = value
                    rand = randstr ?? ""
                    Task { await login() }
                }
                // 不铺白底，让防水墙自己的遮罩盖在 App 上。
                .presentationBackground(.clear)
            }
        }
    }

    private func login() async {
        await MainActor.run {
            busy = true
            status = ""
        }
        do {
            let result = try await YktAPI.shared.loginByPassword(
                account: account.trimmingCharacters(in: .whitespaces),
                password: password, ticket: ticket, randstr: rand)
            let value = Account(uid: result.uid, name: result.name, school: result.school,
                                cookie: result.cookie, server: "https://www.yuketang.cn")
            await MainActor.run { onLogin(value) }
        } catch YktError.needCaptcha {
            await MainActor.run {
                ticket = ""
                rand = ""
                busy = false
                showCaptcha = true
            }
        } catch {
            await MainActor.run {
                busy = false
                status = error.localizedDescription
            }
        }
    }
}

/// 短信验证码登录：手机号 + 验证码。
struct SmsLoginView: View {
    let onLogin: (Account) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var phone = ""
    @State private var code = ""
    @State private var status = ""
    @State private var busy = false
    @State private var sending = false
    @State private var showCaptcha = false
    @State private var ticket = ""
    @State private var rand = ""
    @State private var pendingSend = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                TextField("手机号", text: $phone)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                    .padding(12)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                HStack {
                    TextField("短信验证码", text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                    Button(sending ? "发送中…" : "获取验证码") {
                        pendingSend = true
                        Task { await sendCode() }
                    }
                    .buttonStyle(TonalButtonStyle())
                    .disabled(sending || phone.count != 11)
                }
                .padding(12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                if !status.isEmpty {
                    Text(status)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.onSurfaceVariant)
                }
                Button(busy ? "登录中…" : "登录") {
                    Task { await login() }
                }
                .buttonStyle(TonalButtonStyle())
                .disabled(busy || phone.count != 11 || code.isEmpty)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("验证码登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
            .fullScreenCover(isPresented: $showCaptcha) {
                CaptchaSheet { value, randstr in
                    showCaptcha = false
                    guard let value, !value.isEmpty else {
                        status = "已取消安全验证"
                        return
                    }
                    ticket = value
                    rand = randstr ?? ""
                    if pendingSend {
                        pendingSend = false
                        Task { await sendCode() }
                    } else {
                        Task { await login() }
                    }
                }
                // 不铺白底，让防水墙自己的遮罩盖在 App 上。
                .presentationBackground(.clear)
            }
        }
    }

    private func sendCode() async {
        await MainActor.run {
            sending = true
            status = "正在发送验证码…"
        }
        do {
            try await YktAPI.shared.sendSmsCode(phone: phone, ticket: ticket, randstr: rand)
            await MainActor.run {
                sending = false
                status = "验证码已发送，请查看短信"
            }
        } catch YktError.needCaptcha {
            await MainActor.run {
                ticket = ""
                rand = ""
                sending = false
                showCaptcha = true
            }
        } catch {
            await MainActor.run {
                sending = false
                status = error.localizedDescription
            }
        }
    }

    private func login() async {
        await MainActor.run {
            busy = true
            status = "正在登录…"
        }
        do {
            let result = try await YktAPI.shared.loginBySms(
                phone: phone, code: code, ticket: ticket, randstr: rand)
            let value = Account(uid: result.uid, name: result.name, school: result.school,
                                cookie: result.cookie, server: "https://www.yuketang.cn")
            await MainActor.run { onLogin(value) }
        } catch YktError.needCaptcha {
            await MainActor.run {
                ticket = ""
                rand = ""
                busy = false
                showCaptcha = true
            }
        } catch {
            await MainActor.run {
                busy = false
                status = error.localizedDescription
            }
        }
    }
}
