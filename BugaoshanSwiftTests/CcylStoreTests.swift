import XCTest
@testable import BugaoshanSwift

/// 二课「已报名」列表与详情页报名/取消的同步：详情页只记下变化，tab 再出现时才改列表
@MainActor
final class CcylStoreTests: XCTestCase {

    private func activity(_ id: String) -> CyclActivity {
        CyclActivity.fromJson([
            "activityId": id,
            "activityLibraryId": "lib",
            "activityName": id,
            "startTime": "2026-11-20 18:30:00",
            "endTime": "2026-11-20 20:00:00",
            "status": "A03",
        ])
    }

    /// 线程安全的计数 + 可变的服务端列表
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var _list: [CyclActivity]
        private var _fetches = 0
        init(_ list: [CyclActivity]) { _list = list }
        var list: [CyclActivity] {
            get { lock.withLock { _list } }
            set { lock.withLock { _list = newValue } }
        }
        var fetches: Int { lock.withLock { _fetches } }
        func page(_ page: Int) -> [CyclActivity] {
            lock.withLock {
                _fetches += 1
                return page == 1 ? _list : []
            }
        }
    }

    func testNoChangeDoesNotRefetch() async {
        let server = Server([activity("a")])
        let store = CcylStore()
        await store.loadMine { server.page($0) }
        XCTAssertEqual(server.fetches, 1)

        await store.syncMineIfChanged { server.page($0) }
        XCTAssertEqual(server.fetches, 1, "没有报名/取消时回到 tab 不应重拉")
    }

    func testSignUpRefetchesOnNextSync() async {
        let server = Server([activity("a")])
        let store = CcylStore()
        await store.loadMine { server.page($0) }

        server.list = [activity("a"), activity("b")]
        store.noteSignUpChange(activityId: "b", signedUp: true)
        XCTAssertEqual(store.mine.map(\.id), ["a"], "记下变化时不当场改列表（详情页可能压在列表行上）")

        await store.syncMineIfChanged { server.page($0) }
        XCTAssertEqual(store.mine.map(\.id), ["a", "b"])
        XCTAssertEqual(server.fetches, 2)

        await store.syncMineIfChanged { server.page($0) }
        XCTAssertEqual(server.fetches, 2, "已同步过的变化不再重拉")
    }

    func testCancelRemovesLocallyEvenIfRefetchFails() async {
        let server = Server([activity("a"), activity("b")])
        let store = CcylStore()
        await store.loadMine { server.page($0) }

        store.noteSignUpChange(activityId: "b", signedUp: false)
        await store.syncMineIfChanged { _ in throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(store.mine.map(\.id), ["a"], "取消了的先移走，不等网络")

        // 重拉失败：下次出现还要再拉
        await store.syncMineIfChanged { server.page($0) }
        XCTAssertEqual(server.fetches, 2)
    }

    func testCancelThenSignUpAgainKeepsRow() async {
        let server = Server([activity("a"), activity("b")])
        let store = CcylStore()
        await store.loadMine { server.page($0) }

        store.noteSignUpChange(activityId: "b", signedUp: false)
        store.noteSignUpChange(activityId: "b", signedUp: true)
        await store.syncMineIfChanged { _ in throw URLError(.timedOut) }
        XCTAssertEqual(store.mine.map(\.id), ["a", "b"], "同一次停留里取消后又报上，不应移走")
    }

    /// 系列详情的「已报名」：列表 + 还没同步到列表的报名/取消，详情页压着时也立刻反映
    func testSignedUpIdsOverlayPendingChanges() async {
        let server = Server([activity("a"), activity("b")])
        let store = CcylStore()
        await store.loadMine { server.page($0) }
        XCTAssertEqual(store.signedUpActivityIds, ["a", "b"])

        store.noteSignUpChange(activityId: "c", signedUp: true)
        store.noteSignUpChange(activityId: "b", signedUp: false)
        XCTAssertEqual(store.signedUpActivityIds, ["a", "c"])
        XCTAssertEqual(store.mine.map(\.id), ["a", "b"], "列表本身仍不动")

        // 重拉失败：叠加的变化保留
        await store.syncMineIfChanged { _ in throw URLError(.timedOut) }
        XCTAssertEqual(store.signedUpActivityIds, ["a", "c"])

        // 同步成功后以服务端列表为准，叠加清空
        server.list = [activity("a"), activity("c")]
        await store.syncMineIfChanged { server.page($0) }
        XCTAssertTrue(store.pendingSignUps.isEmpty)
        XCTAssertEqual(store.signedUpActivityIds, ["a", "c"])
    }

    func testChangeDuringFetchStaysPending() async {
        let server = Server([activity("a")])
        let store = CcylStore()
        await store.loadMine { server.page($0) }

        store.noteSignUpChange(activityId: "b", signedUp: true)
        // 拉取途中又报了一场：这次结果不算同步到最新
        await store.syncMineIfChanged { page in
            await MainActor.run { store.noteSignUpChange(activityId: "c", signedUp: true) }
            return server.page(page)
        }
        XCTAssertEqual(store.signedUpActivityIds, ["a", "b", "c"], "途中的变化不随这次结果清掉")
        server.list = [activity("a"), activity("b"), activity("c")]
        await store.syncMineIfChanged { server.page($0) }
        XCTAssertEqual(store.mine.map(\.id), ["a", "b", "c"])
    }
}
