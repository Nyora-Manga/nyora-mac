import Foundation
import XCTest
@testable import NyoraApp

@MainActor
final class HelperImageDataLoaderTests: XCTestCase {
    func testTrustedHelperChallengePostsClearanceAndRetriesOnce() async throws {
        let helperBaseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:56587"))
        let imageURL = try XCTUnwrap(URL(string:
            "http://127.0.0.1:56587/image?u=https%3A%2F%2Fcdn.example%2F01.jpg"
        ))
        let imageBytes = Data([0xff, 0xd8, 0xff, 0xd9])
        let transport = ScriptedImageTransport(
            responses: [
                HelperImageHTTPResponse(
                    data: Data(#"{"error":"Cloudflare challenge: cdn.example"}"#.utf8),
                    statusCode: 502
                ),
                HelperImageHTTPResponse(data: imageBytes, statusCode: 200),
            ],
            clearance: "cf_clearance=solved"
        )
        let loader = HelperImageDataLoader(
            helperBaseURL: helperBaseURL,
            fetch: { url in try await transport.fetch(url) },
            solve: { host in await transport.solve(host) },
            postClearance: { host, cookie in await transport.postClearance(host: host, cookie: cookie) }
        )

        let data = try await loader.data(from: imageURL)
        let snapshot = await transport.snapshot()

        XCTAssertEqual(data, imageBytes)
        XCTAssertEqual(snapshot.fetchedURLs, [imageURL, imageURL])
        XCTAssertEqual(snapshot.solvedHosts, ["cdn.example"])
        XCTAssertEqual(snapshot.clearances.count, 1)
        XCTAssertEqual(snapshot.clearances.first?.host, "cdn.example")
        XCTAssertEqual(snapshot.clearances.first?.cookie, "cf_clearance=solved")
    }

    func testUntrustedURLCannotTriggerCloudflarePromptOrRetry() async throws {
        let helperBaseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:56587"))
        let externalURL = try XCTUnwrap(URL(string: "https://images.example/image"))
        let transport = ScriptedImageTransport(
            responses: [
                HelperImageHTTPResponse(
                    data: Data(#"{"error":"Cloudflare challenge: images.example"}"#.utf8),
                    statusCode: 502
                ),
                HelperImageHTTPResponse(data: Data([0xff, 0xd8]), statusCode: 200),
            ],
            clearance: "cf_clearance=should-not-be-used"
        )
        let loader = HelperImageDataLoader(
            helperBaseURL: helperBaseURL,
            fetch: { url in try await transport.fetch(url) },
            solve: { host in await transport.solve(host) },
            postClearance: { host, cookie in await transport.postClearance(host: host, cookie: cookie) }
        )

        do {
            _ = try await loader.data(from: externalURL)
            XCTFail("An untrusted HTTP error must not be recovered through the helper solver")
        } catch let error as HelperError {
            XCTAssertEqual(error.cloudflareHost, "images.example")
        }
        let snapshot = await transport.snapshot()

        XCTAssertEqual(snapshot.fetchedURLs, [externalURL])
        XCTAssertTrue(snapshot.solvedHosts.isEmpty)
        XCTAssertTrue(snapshot.clearances.isEmpty)
    }

    func testSecondChallengeIsSurfacedWithoutAnotherSolveOrFetch() async throws {
        let helperBaseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:56587"))
        let imageURL = try XCTUnwrap(URL(string:
            "http://127.0.0.1:56587/image?u=https%3A%2F%2Fcdn.example%2F01.jpg"
        ))
        let challenge = HelperImageHTTPResponse(
            data: Data(#"{"error":"Cloudflare challenge: cdn.example"}"#.utf8),
            statusCode: 502
        )
        let transport = ScriptedImageTransport(
            responses: [challenge, challenge],
            clearance: "cf_clearance=rejected"
        )
        let loader = HelperImageDataLoader(
            helperBaseURL: helperBaseURL,
            fetch: { url in try await transport.fetch(url) },
            solve: { host in await transport.solve(host) },
            postClearance: { host, cookie in await transport.postClearance(host: host, cookie: cookie) }
        )

        do {
            _ = try await loader.data(from: imageURL)
            XCTFail("The second challenge must be surfaced")
        } catch let error as HelperError {
            XCTAssertEqual(error.cloudflareHost, "cdn.example")
        }
        let snapshot = await transport.snapshot()

        XCTAssertEqual(snapshot.fetchedURLs, [imageURL, imageURL])
        XCTAssertEqual(snapshot.solvedHosts, ["cdn.example"])
        XCTAssertEqual(snapshot.clearances.count, 1)
    }
}

private actor ScriptedImageTransport {
    struct Snapshot: Sendable {
        let fetchedURLs: [URL]
        let solvedHosts: [String]
        let clearances: [(host: String, cookie: String)]
    }

    private var responses: [HelperImageHTTPResponse]
    private let clearance: String?
    private var fetchedURLs: [URL] = []
    private var solvedHosts: [String] = []
    private var clearances: [(host: String, cookie: String)] = []

    init(responses: [HelperImageHTTPResponse], clearance: String?) {
        self.responses = responses
        self.clearance = clearance
    }

    func fetch(_ url: URL) throws -> HelperImageHTTPResponse {
        fetchedURLs.append(url)
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        return responses.removeFirst()
    }

    func solve(_ host: String) -> String? {
        solvedHosts.append(host)
        return clearance
    }

    func postClearance(host: String, cookie: String) {
        clearances.append((host: host, cookie: cookie))
    }

    func snapshot() -> Snapshot {
        Snapshot(fetchedURLs: fetchedURLs, solvedHosts: solvedHosts, clearances: clearances)
    }
}
