import Foundation
import Testing
@testable import NyoraApp

private actor BackupTransportSpy: NyoraBackupTransport {
    private let responseData: Data
    private let statusCode: Int
    private var requests: [URLRequest] = []

    init(responseData: Data, statusCode: Int = 200) {
        self.responseData = responseData
        self.statusCode = statusCode
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let response = try #require(
            HTTPURLResponse(
                url: request.url ?? URL(string: "http://127.0.0.1")!,
                statusCode: statusCode,
                httpVersion: nil,
                headerFields: nil
            )
        )
        return (responseData, response)
    }

    func onlyRequest() throws -> URLRequest {
        try #require(requests.count == 1)
        return requests[0]
    }
}

struct NyoraBackupBridgeTests {
    private let baseURL = URL(string: "http://127.0.0.1:8787")!

    @Test
    func exportReturnsArchiveBytesWithoutUTF8RoundTrip() async throws {
        let archive = Data([0x50, 0x4b, 0x03, 0x04, 0x80, 0xff, 0x00])
        let transport = BackupTransportSpy(responseData: archive)
        let bridge = NyoraHelperBridge(backupTransport: transport, baseURL: baseURL)

        let result = try await bridge.backupExport()

        #expect(result == archive)
        let request = try await transport.onlyRequest()
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/backup/export")
    }

    @Test
    func planningUsesModeRouteMediaTypeAndExactArchiveBody() async throws {
        let archive = Data([0x50, 0x4b, 0x03, 0x04, 0x80, 0xff])
        let transport = BackupTransportSpy(responseData: Self.planJSON(mode: "replace"))
        let bridge = NyoraHelperBridge(backupTransport: transport, baseURL: baseURL)

        let plan = try await bridge.backupPlan(archive, mode: .replace)

        #expect(plan.mode == .replace)
        #expect(plan.sections["manga"]?.updates == 2)
        let request = try await transport.onlyRequest()
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/backup/plan")
        #expect(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems == [
            URLQueryItem(name: "mode", value: "replace")
        ])
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/vnd.nyora.backup")
        #expect(request.httpBody == archive)
    }

    @Test
    func applyingDecodesTheSharedResultContract() async throws {
        let archive = Data([0x50, 0x4b, 0x03, 0x04, 0xff])
        let response = """
        {
          "ok": true,
          "plan": \(String(decoding: Self.planJSON(mode: "merge"), as: UTF8.self)),
          "applied": {"manga": 3, "history": 1}
        }
        """.data(using: .utf8)!
        let transport = BackupTransportSpy(responseData: response)
        let bridge = NyoraHelperBridge(backupTransport: transport, baseURL: baseURL)

        let result = try await bridge.backupApply(archive, mode: .merge)

        #expect(result.ok)
        #expect(result.plan.mode == .merge)
        #expect(result.applied == ["manga": 3, "history": 1])
        let request = try await transport.onlyRequest()
        #expect(request.url?.path == "/backup/import")
        #expect(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems == [
            URLQueryItem(name: "mode", value: "merge")
        ])
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/vnd.nyora.backup")
        #expect(request.httpBody == archive)
    }

    @Test
    func restorePlanDTORequiresEverySharedResponseField() throws {
        let plan = try JSONDecoder().decode(HelperRestorePlan.self, from: Self.planJSON(mode: "merge"))

        #expect(plan.mode == .merge)
        #expect(plan.archiveId == "11111111-2222-3333-4444-555555555555")
        #expect(plan.createdAt == "2026-08-21T10:20:30.000Z")
        #expect(plan.platform == "linux")
        #expect(plan.sections["manga"] == HelperRestoreSectionPlan(
            additions: 1,
            updates: 2,
            deletions: 3,
            unchanged: 4
        ))
        #expect(plan.unresolvedSources == ["data:missing"])
        #expect(plan.omissions == ["local-media": 5])
        #expect(plan.warnings == ["Catalogue source is not installed"])
    }

    private static func planJSON(mode: String) -> Data {
        """
        {
          "mode": "\(mode)",
          "archiveId": "11111111-2222-3333-4444-555555555555",
          "createdAt": "2026-08-21T10:20:30.000Z",
          "platform": "linux",
          "sections": {
            "manga": {"additions": 1, "updates": 2, "deletions": 3, "unchanged": 4}
          },
          "unresolvedSources": ["data:missing"],
          "omissions": {"local-media": 5},
          "warnings": ["Catalogue source is not installed"]
        }
        """.data(using: .utf8)!
    }
}
