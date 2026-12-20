import SwiftUI
import UIKit

struct LoginView: View {
    let onLogin: (Account) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var qr: QrInfo?
    @State private var image: UIImage?
    @State private var status = "正在获取二维码…"
    @State private var pollTask: Task<Void, Never>?
    @State private var showPasswordLogin = false
    @State private var showSmsLogin = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Text("使用微信扫码登录雨课堂")
                    .font(.system(size: 16, weight: .semibold))
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Theme.surface)
                        .frame(width: 260, height: 260)
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.none)
                            .scaledToFit()
                            .frame(width: 230, height: 230)
                    } else {
                        ProgressView()
                    }
                }
                Text(status)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                Button("刷新二维码") { load() }
                    .buttonStyle(TonalButtonStyle())
                HStack(spacing: 10) {
                    Button("密码登录") { showPasswordLogin = true }
                        .buttonStyle(TonalButtonStyle())
                    Button("验证码登录") { showSmsLogin = true }
                        .buttonStyle(TonalButtonStyle())
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("扫码登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { load() }
            .onDisappear {
                pollTask?.cancel()
                pollTask = nil
            }
            .sheet(isPresented: $showPasswordLogin) {
                PasswordLoginView { account in
                    onLogin(account)
                    dismiss()
                }
            }
            .sheet(isPresented: $showSmsLogin) {
                SmsLoginView { account in
                    onLogin(account)
                    dismiss()
                }
            }
        }
    }

    private func load() {
        pollTask?.cancel()
        qr = nil
        image = nil
        status = "正在获取二维码…"
        pollTask = Task {
            do {
                let info = try await YktAPI.shared.qrPreInfo()
                let decoded = await decode(info.image)
                await MainActor.run {
                    qr = info
                    image = decoded
                    status = "请用微信扫码，登录后自动完成"
                }
                poll(info)
            } catch {
                await MainActor.run { status = error.localizedDescription }
            }
        }
    }

    private func poll(_ info: QrInfo) {
        pollTask = Task {
            while !Task.isCancelled {
                do {
                    if let result = try await YktAPI.shared.pollLogin(token: info.token) {
                        let account = Account(uid: result.uid, name: result.name,
                                              school: result.school, cookie: result.cookie,
                                              server: "https://www.yuketang.cn")
                        await MainActor.run { onLogin(account) }
                        return
                    }
                } catch {
                    await MainActor.run { status = error.localizedDescription }
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func decode(_ text: String) async -> UIImage? {
        if text.hasPrefix("data:"), let comma = text.firstIndex(of: ",") {
            let base64 = String(text[text.index(after: comma)...])
            if let data = Data(base64Encoded: base64) { return UIImage(data: data) }
        }
        if text.hasPrefix("http"), let url = URL(string: text),
           let (data, _) = try? await URLSession.shared.data(from: url) {
            return UIImage(data: data)
        }
        if let data = Data(base64Encoded: text) { return UIImage(data: data) }
        return nil
    }
}
