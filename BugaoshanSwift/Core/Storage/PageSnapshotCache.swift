import Foundation

/// 页面数据的本地快照（成绩、计划完成度、体测；另存抢课队列）：进页面先显示上次拉到的数据，再后台刷新；
/// 离线或自动登录没成功时也能看到上次的数据。
///
/// - 一类数据一个 JSON 文件，放 Application Support/PageSnapshots/（不进备份），带所属账号与拉取时刻
/// - 登出清空（`AppEnvironment.logout`）；登录到别的账号时丢弃不属于它的快照（`didSignIn`）；
///   页面刷新前还会再核对一次所属账号
/// - 模型字段变了解不出来时当作没有快照，并删掉旧文件
///
/// 读写都是同步的小文件 IO（几十到几百 KB，毫秒级）：页面在 `onAppear` 里同步读，首帧就有数据
/// （推入转场期间每次 `await` 约 0.25 秒，异步读会让内容中途才冒出来）。
final class PageSnapshotCache: Sendable {

    enum Key: String, CaseIterable, Sendable {
        case grades
        case planCompletion = "plan_completion"
        case fitness
        /// 抢课队列、间隔与日志（CourseGrabCenter）
        case courseGrab = "course_grab"
    }

    struct Snapshot<Value: Codable & Sendable>: Codable, Sendable {
        /// 所属账号（ScuAuth principal）
        var owner: String?
        var fetchedAt: Date
        var value: Value

        /// 距拉取已超过 interval：进页面时该后台刷新了
        func isStale(after interval: TimeInterval, now: Date = Date()) -> Bool {
            now.timeIntervalSince(fetchedAt) > interval
        }
    }

    /// 只解出所属账号，用于不知道 Value 类型时的清理
    private struct OwnerProbe: Decodable {
        var owner: String?
    }

    private let directory: URL?

    init(directory: URL? = PageSnapshotCache.defaultDirectory()) {
        self.directory = directory
    }

    static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("PageSnapshots", isDirectory: true)
    }

    private func fileURL(_ key: Key) -> URL? {
        directory?.appendingPathComponent("\(key.rawValue).json")
    }

    /// 读快照。viewer 是此刻已知的登录账号（可能还没恢复出来，为 nil）：已知且与快照所属账号
    /// 不同时不返回，免得把上一个账号的数据显示给当前账号
    func read<Value: Codable & Sendable>(
        _ key: Key, as type: Value.Type = Value.self, viewer: String? = nil
    ) -> Snapshot<Value>? {
        guard let url = fileURL(key), let data = try? Data(contentsOf: url) else { return nil }
        guard let snapshot = try? JSONDecoder().decode(Snapshot<Value>.self, from: data) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        if let viewer, let owner = snapshot.owner, viewer != owner { return nil }
        return snapshot
    }

    func write<Value: Codable & Sendable>(
        _ value: Value, for key: Key, owner: String?, at date: Date = Date()
    ) {
        guard let directory, let url = fileURL(key) else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            // 可随时重新拉取的数据，不占备份
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        }
        let snapshot = Snapshot(owner: owner, fetchedAt: date, value: value)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func remove(_ key: Key) {
        guard let url = fileURL(key) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func removeAll() {
        Key.allCases.forEach(remove)
    }

    /// 登录成功后调用：丢弃不属于 owner 的快照（与 ExamScheduleStore 同一口径，严格相等才保留）
    func removeSnapshots(notOwnedBy owner: String?) {
        for key in Key.allCases {
            guard let url = fileURL(key), let data = try? Data(contentsOf: url) else { continue }
            let probe = try? JSONDecoder().decode(OwnerProbe.self, from: data)
            if probe == nil || probe?.owner != owner {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
