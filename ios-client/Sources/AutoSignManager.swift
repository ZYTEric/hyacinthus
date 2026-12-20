import Foundation
import UIKit
import Combine
import UserNotifications

/// 自动签到 / 巡课签到开关与延迟；按账号隔离，默认全关。
enum SignPrefs {
    static let minDelay = 25
    static let maxDelay = 90
    static let defaultDelay = 30
    static let delayOptions = [25, 30, 45, 60, 90]

    private static var defaults: UserDefaults { .standard }

    static func auto(_ uid: String) -> Bool {
        defaults.bool(forKey: "autoSign:\(uid)")
    }

    static func setAuto(_ uid: String, _ enabled: Bool) {
        defaults.set(enabled, forKey: "autoSign:\(uid)")
    }

    static func patrol(_ uid: String) -> Bool {
        defaults.bool(forKey: "patrolSign:\(uid)")
    }

    static func setPatrol(_ uid: String, _ enabled: Bool) {
        defaults.set(enabled, forKey: "patrolSign:\(uid)")
    }

    static func delay(_ uid: String) -> Int {
        let saved = defaults.object(forKey: "signDelay:\(uid)") as? Int ?? defaultDelay
        return max(minDelay, min(maxDelay, saved))
    }

    static func setDelay(_ uid: String, _ seconds: Int) {
        defaults.set(max(minDelay, min(maxDelay, seconds)), forKey: "signDelay:\(uid)")
    }

    /// 用户是否已经确认过自动签到风险说明。
    static func acknowledged(_ uid: String) -> Bool {
        defaults.bool(forKey: "autoSignAck:\(uid)")
    }

    static func setAcknowledged(_ uid: String, _ value: Bool) {
        defaults.set(value, forKey: "autoSignAck:\(uid)")
    }

    static func clear(_ uid: String) {
        defaults.removeObject(forKey: "autoSign:\(uid)")
        defaults.removeObject(forKey: "patrolSign:\(uid)")
        defaults.removeObject(forKey: "signDelay:\(uid)")
    }
}

/// 本机自动签到任务：每 3 秒检查进行中的课堂，按延迟用巡课入口（91/92）签到。
/// 完全在本机执行，不依赖云端共享；退到后台时用后台任务尽量延续轮询。
@MainActor
final class AutoSignManager: ObservableObject {
    static let shared = AutoSignManager()

    @Published private(set) var running = false

    private weak var app: AppState?
    private var loop: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// 以 uid:lessonId 为键记录首次看到课堂的时间与已尝试集合；切号或停止时清空。
    private var firstSeen: [String: Date] = [:]
    private var attempted: Set<String> = []
    private var currentUID = ""
    private let pollSeconds: UInt64 = 3

    private init() {}

    func bind(_ app: AppState) {
        self.app = app
        sync()
    }

    private var enabledAccount: Account? {
        guard let account = app?.active,
              SignPrefs.auto(account.uid), SignPrefs.patrol(account.uid) else { return nil }
        return account
    }

    /// 按当前账号的开关同步任务：开启则启动轮询，关闭则停止。
    func sync() {
        if let account = enabledAccount {
            start(uid: account.uid)
        } else {
            stop()
        }
    }

    private func start(uid: String) {
        if currentUID != uid {
            currentUID = uid
            firstSeen.removeAll()
            attempted.removeAll()
        }
        guard !running else { return }
        running = true
        requestNotificationPermission()
        let seconds = pollSeconds
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollOnce()
                do {
                    try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                } catch {
                    break
                }
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        running = false
        currentUID = ""
        firstSeen.removeAll()
        attempted.removeAll()
        endBackgroundTaskIfNeeded()
    }

    /// App 进入后台时申请一段后台执行时间，尽可能延续轮询直到系统收回。
    func didEnterBackground() {
        guard running else { return }
        endBackgroundTaskIfNeeded()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "AutoSign") { [weak self] in
            Task { @MainActor in
                self?.endBackgroundTaskIfNeeded()
            }
        }
    }

    func willEnterForeground() {
        endBackgroundTaskIfNeeded()
        sync()
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func pollOnce() async {
        guard let app, let account = app.active else {
            stop()
            return
        }
        let uid = account.uid
        guard SignPrefs.auto(uid), SignPrefs.patrol(uid) else {
            stop()
            return
        }
        if currentUID != uid {
            currentUID = uid
            firstSeen.removeAll()
            attempted.removeAll()
        }
        let lessons: [Lesson]
        do {
            lessons = try await YktAPI.shared.activeLessons(cookie: account.cookie)
        } catch {
            // 网络波动时下一轮再查
            return
        }
        guard running, currentUID == uid else { return }
        let now = Date()
        let delay = TimeInterval(SignPrefs.delay(uid))
        for lesson in lessons {
            let key = "\(uid):\(lesson.id)"
            if attempted.contains(key) { continue }
            if firstSeen[key] == nil { firstSeen[key] = now }
        }
        for lesson in lessons {
            let key = "\(uid):\(lesson.id)"
            if attempted.contains(key) { continue }
            guard let first = firstSeen[key] else { continue }
            let jitter = TimeInterval(Self.jitterMilliseconds(lesson.id)) / 1000
            if now < first.addingTimeInterval(delay - jitter) { continue }
            attempted.insert(key)
            // 等待网络返回期间可能已经切号或关闭开关，此时不再用旧账号签到。
            guard app.active?.uid == uid, SignPrefs.auto(uid), SignPrefs.patrol(uid) else { return }
            do {
                _ = try await YktAPI.shared.checkInByPatrol(lessonId: lesson.id, account: account)
                guard running, currentUID == uid, app.active?.uid == uid else { return }
                notify(title: "已自动签到", body: lesson.title)
                await app.refreshLessons()
            } catch {
                guard running, currentUID == uid, app.active?.uid == uid else { return }
                notify(title: "自动签到失败", body: "\(lesson.title)：\(error.localizedDescription)")
            }
        }
    }

    /// 与 Android 的 Math.abs(lessonId.hashCode()) % 5000 对齐，保证同一节课的抖动固定。
    private static func jitterMilliseconds(_ text: String) -> Int {
        var hash: Int32 = 0
        for scalar in text.unicodeScalars {
            hash = hash &* 31 &+ Int32(truncatingIfNeeded: scalar.value)
        }
        return abs(Int(hash)) % 5000
    }

    private func requestNotificationPermission() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "auto-sign-\(UUID().uuidString)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
