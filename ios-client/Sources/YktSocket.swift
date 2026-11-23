import Foundation

/// RainClassroom classroom socket: hello, heartbeat and automatic reconnect.
final class YktSocket {
    private let lessonId: String
    private let userId: String
    private let lessonToken: String
    private let cookie: String
    private let site: URL
    private var session: URLSession
    private var task: URLSessionWebSocketTask?
    private var heartbeat: Task<Void, Never>?
    private var reconnect: Task<Void, Never>?
    private var closed = false

    var onEvent: (([String: Any]) -> Void)?
    var onOpen: (() -> Void)?
    var onClosed: ((String) -> Void)?

    init(site: String, lessonId: String, userId: String, lessonToken: String, cookie: String) {
        self.site = URL(string: site) ?? URL(string: "https://www.yuketang.cn")!
        self.lessonId = lessonId
        self.userId = userId
        self.lessonToken = lessonToken
        self.cookie = cookie
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: config)
    }

    func connect() {
        closed = false
        connectNow()
    }

    func close() {
        closed = true
        heartbeat?.cancel()
        heartbeat = nil
        reconnect?.cancel()
        reconnect = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session.invalidateAndCancel()
    }

    private func connectNow() {
        guard !closed else { return }
        guard let url = URL(string: "wss://\(site.host ?? "www.yuketang.cn")/wsapp/") else { return }
        var request = URLRequest(url: url)
        request.setValue("Upgrade", forHTTPHeaderField: "Connection")
        request.setValue("websocket", forHTTPHeaderField: "Upgrade")
        request.setValue(site.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue(site.absoluteString + "/lesson/fullscreen/v3/", forHTTPHeaderField: "Referer")
        request.setValue("Android", forHTTPHeaderField: "User-Agent")
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        let socket = session.webSocketTask(with: request)
        task = socket
        socket.resume()

        let hello: [String: Any] = [
            "op": "hello",
            "userid": userId,
            "avatar": "",
            "role": "student",
            "auth": lessonToken,
            "lessonid": lessonId,
            "ver": 1
        ]
        if let data = try? JSONSerialization.data(withJSONObject: hello),
           let text = String(data: data, encoding: .utf8) {
            socket.send(.string(text)) { _ in }
        }

        DispatchQueue.main.async { [weak self] in self?.onOpen?() }
        startHeartbeat()
        receiveLoop(socket)
    }

    private func receiveLoop(_ socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            guard let self else { return }
            if self.closed { return }
            switch result {
            case .success(let message):
                let text: String?
                switch message {
                case .string(let value): text = value
                case .data(let data): text = String(data: data, encoding: .utf8)
                @unknown default: text = nil
                }
                if let text,
                   let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                    DispatchQueue.main.async { self.onEvent?(object) }
                }
                self.receiveLoop(socket)
            case .failure(let error):
                self.handleDrop(error.localizedDescription)
            }
        }
    }

    private func handleDrop(_ reason: String) {
        guard !closed else { return }
        heartbeat?.cancel()
        heartbeat = nil
        DispatchQueue.main.async { [weak self] in self?.onClosed?(reason.isEmpty ? "连接已断开" : reason) }
        reconnect?.cancel()
        reconnect = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self, !self.closed else { return }
            self.connectNow()
        }
    }

    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self, !self.closed, let socket = self.task else { return }
                let body: [String: Any] = ["op": "xintiao", "lessonid": self.lessonId]
                if let data = try? JSONSerialization.data(withJSONObject: body),
                   let text = String(data: data, encoding: .utf8) {
                    socket.send(.string(text)) { _ in }
                }
            }
        }
    }
}
