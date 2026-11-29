import XCTest
@testable import NyoraApp

@MainActor
final class MacCloudflareSessionCoordinatorTests: XCTestCase {
    private final class SessionMarker {
        let host: String

        init(host: String) {
            self.host = host
        }
    }

    @MainActor
    private final class ManualGate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var isOpen = false
        private(set) var isWaiting = false

        func wait() async {
            guard !isOpen else { return }
            isWaiting = true
            await withCheckedContinuation { continuation = $0 }
        }

        func open() {
            isOpen = true
            continuation?.resume()
            continuation = nil
        }
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<1_000 {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("Timed out waiting for asynchronous test condition")
    }

    func testHostSessionStoreReusesAAfterCreatingB() {
        var creationCount = 0
        let store = CloudflareHostSessionStore<SessionMarker> { host in
            creationCount += 1
            return SessionMarker(host: host)
        }

        let firstA = store.session(for: "A.example")
        let sessionB = store.session(for: "b.example")
        guard let relaySessionA = store.existingSession(for: "a.example") else {
            return XCTFail("Host A session disappeared after Host B was created")
        }

        XCTAssertTrue(firstA === relaySessionA)
        XCTAssertFalse(firstA === sessionB)
        XCTAssertEqual(firstA.host, "a.example")
        XCTAssertEqual(creationCount, 2)
    }

    func testDifferentHostSolvesNeverOverlap() async {
        let coordinator = CloudflareSolveCoordinator()
        let firstGate = ManualGate()
        var events: [String] = []

        let first = Task { @MainActor in
            await coordinator.run(host: "a.example") {
                events.append("a:start")
                await firstGate.wait()
                events.append("a:end")
                return "a-clearance"
            }
        }
        await waitUntil { firstGate.isWaiting }

        var secondCallerStarted = false
        let second = Task { @MainActor in
            secondCallerStarted = true
            return await coordinator.run(host: "b.example") {
                events.append("b:start")
                events.append("b:end")
                return "b-clearance"
            }
        }
        await waitUntil { secondCallerStarted }
        firstGate.open()

        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertEqual(firstResult, "a-clearance")
        XCTAssertEqual(secondResult, "b-clearance")
        XCTAssertEqual(events, ["a:start", "a:end", "b:start", "b:end"])
    }

    func testSameHostSolvesCoalesceCaseInsensitively() async {
        let coordinator = CloudflareSolveCoordinator()
        let solveGate = ManualGate()
        var invocationCount = 0

        let first = Task { @MainActor in
            await coordinator.run(host: "Protected.Example") {
                invocationCount += 1
                await solveGate.wait()
                return "shared-clearance"
            }
        }
        await waitUntil { solveGate.isWaiting }

        var secondCallerStarted = false
        let second = Task { @MainActor in
            secondCallerStarted = true
            return await coordinator.run(host: "protected.example") {
                invocationCount += 1
                return "unexpected-second-clearance"
            }
        }
        await waitUntil { secondCallerStarted }
        solveGate.open()

        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertEqual(firstResult, "shared-clearance")
        XCTAssertEqual(secondResult, "shared-clearance")
        XCTAssertEqual(invocationCount, 1)
    }
}
