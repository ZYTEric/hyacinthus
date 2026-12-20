import SwiftUI
import WebKit

/// 腾讯防水墙：全屏 WKWebView 挂载 TCaptcha，回调 ticket/randstr。
struct CaptchaSheet: View {
    let onResult: (String?, String?) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            CaptchaWebView { ticket, rand in
                dismiss()
                onResult(ticket, rand)
            }
            .ignoresSafeArea()
            Button("取消") {
                dismiss()
                onResult(nil, nil)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(.black.opacity(0.55), in: Capsule())
            .foregroundStyle(.white)
            .padding(.top, 12)
            .padding(.trailing, 16)
        }
        .interactiveDismissDisabled()
    }
}

struct CaptchaWebView: UIViewRepresentable {
    let onResult: (String?, String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onResult: onResult) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "TCap")
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isOpaque = false
        web.loadHTMLString(Self.html, baseURL: URL(string: "https://appassets.local/"))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    private static let html = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1,user-scalable=no">
    <style>html,body{margin:0;padding:0;height:100%;background:transparent}</style>
    <script src="https://turing.captcha.qcloud.com/TCaptcha.js"></script></head>
    <body><script>
    (function () {
      function post(payload) {
        try { window.webkit.messageHandlers.TCap.postMessage(JSON.stringify(payload)); } catch (e) {}
      }
      if (typeof TencentCaptcha !== 'function') { post({ error: 'sdk' }); return; }
      var match = location.search.match(/[?&]appId=([^&]+)/);
      var appId = match ? decodeURIComponent(match[1]) : '2091064951';
      new TencentCaptcha(appId, function (res) {
        if (res && res.ret === 0 && res.ticket) {
          post({ ticket: res.ticket, randstr: res.randstr });
        } else {
          post({ error: String(res && res.ret) });
        }
      }, { needFeedBack: false }).show();
    })();
    </script></body></html>
    """

    final class Coordinator: NSObject, WKScriptMessageHandler {
        private let onResult: (String?, String?) -> Void
        private var done = false

        init(onResult: @escaping (String?, String?) -> Void) {
            self.onResult = onResult
        }

        func userContentController(_ controller: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard !done else { return }
            done = true
            guard let text = message.body as? String,
                  let data = text.data(using: .utf8),
                  let row = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let ticket = row["ticket"] as? String, !ticket.isEmpty
            else {
                DispatchQueue.main.async { self.onResult(nil, nil) }
                return
            }
            let rand = row["randstr"] as? String ?? ""
            DispatchQueue.main.async { self.onResult(ticket, rand) }
        }
    }
}
