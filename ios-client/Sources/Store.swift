import Foundation
import UIKit
import CryptoKit

@MainActor
final class AppState: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var activeUID: String = ""
    @Published var lessons: [Lesson] = []
    @Published var busy = false
    @Published var statusText: String = ""

    private let defaults = UserDefaults.standard

    init() {
        loadAccounts()
    }

    var active: Account? {
        accounts.first { $0.uid == activeUID } ?? accounts.first
    }

    var site: String { active?.server ?? "https://www.yuketang.cn" }

    func loadAccounts() {
        if let data = defaults.data(forKey: "accounts"),
           let rows = try? JSONDecoder().decode([Account].self, from: data) {
            accounts = rows
        }
        activeUID = defaults.string(forKey: "activeUid") ?? ""
        if active == nil { activeUID = accounts.first?.uid ?? "" }
    }

    func save(_ account: Account) {
        accounts.removeAll { $0.uid == account.uid }
        accounts.insert(account, at: 0)
        activeUID = account.uid
        persist()
    }

    func activate(_ uid: String) {
        activeUID = uid
        persist()
    }

    func removeActive() {
        guard let active else { return }
        accounts.removeAll { $0.uid == active.uid }
        activeUID = accounts.first?.uid ?? ""
        persist()
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(accounts), forKey: "accounts")
        defaults.set(activeUID, forKey: "activeUid")
    }

    func refreshLessons() async {
        guard let account = active else { lessons = []; return }
        busy = true
        statusText = "正在读取课堂…"
        defer { busy = false }
        do {
            lessons = try await YktAPI.shared.activeLessons(cookie: account.cookie)
            statusText = lessons.isEmpty ? "当前没有进行中的课堂" : "共 \(lessons.count) 节进行中的课堂"
        } catch {
            lessons = []
            statusText = error.localizedDescription
        }
    }

    func enter(_ lesson: Lesson) async -> LessonEntry? {
        guard let account = active else { return nil }
        busy = true
        statusText = "正在签到…"
        defer { busy = false }
        do {
            return try await YktAPI.shared.enterLesson(lesson, account: account)
        } catch {
            statusText = error.localizedDescription
            return nil
        }
    }
}

/// Disk-backed slide image cache, keyed by URL path so refreshed auth keys reuse the same file.
actor SlideCache {
    static let shared = SlideCache()

    private var memory: [String: UIImage] = [:]
    private let ttl: TimeInterval = 12 * 60 * 60

    func image(for url: String) async throws -> UIImage {
        if let cached = memory[url] { return cached }
        guard let remote = URL(string: url) else { throw YktError.message("图片地址无效") }
        let file = cacheFile(for: remote)
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let modified = attributes?[.modificationDate] as? Date ?? .distantPast
        if let data = try? Data(contentsOf: file),
           Date().timeIntervalSince(modified) < ttl,
           let image = UIImage(data: data) {
            memory[url] = image
            return image
        }
        let (data, response) = try await URLSession.shared.data(from: remote)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let image = UIImage(data: data) else {
            throw YktError.message("课件图片加载失败")
        }
        try? data.write(to: file, options: .atomic)
        if memory.count > 60 { memory.removeAll() }
        memory[url] = image
        return image
    }

    func prefetch(_ urls: [String]) async {
        for url in urls {
            if Task.isCancelled { return }
            _ = try? await image(for: url)
        }
    }

    func clear() {
        memory.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    private var directory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("slides", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cacheFile(for url: URL) -> URL {
        let key = SHA256.hash(data: Data((url.path.isEmpty ? url.absoluteString : url.path).utf8))
        let name = key.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".img")
    }
}

/// Stores presentations that were opened, so the 课件 tab works offline.
actor PresentationCache {
    static let shared = PresentationCache()

    struct Entry: Codable, Identifiable {
        var id: String { presentation.id }
        var presentation: Presentation
        var savedAt: Date
    }

    func save(_ presentation: Presentation) {
        var rows = all()
        rows.removeAll { $0.presentation.id == presentation.id }
        rows.insert(Entry(presentation: presentation, savedAt: Date()), at: 0)
        rows = Array(rows.prefix(5))
        if let data = try? JSONEncoder().encode(rows) {
            try? data.write(to: file, options: .atomic)
        }
    }

    func all() -> [Entry] {
        guard let data = try? Data(contentsOf: file),
              let rows = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        let cutoff = Date().addingTimeInterval(-12 * 60 * 60)
        return rows.filter { $0.savedAt > cutoff }
    }

    func remove(_ id: String) {
        let rows = all().filter { $0.presentation.id != id }
        if let data = try? JSONEncoder().encode(rows) {
            try? data.write(to: file, options: .atomic)
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: file)
    }

    private var file: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("presentations.json")
    }
}
