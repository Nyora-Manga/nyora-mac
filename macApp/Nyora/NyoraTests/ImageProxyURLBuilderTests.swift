import Foundation
import XCTest
@testable import NyoraApp

final class ImageProxyURLBuilderTests: XCTestCase {
    func testAlreadyProxiedPageIsNotWrappedAgain() throws {
        let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:56587"))
        let existingURL = try XCTUnwrap(URL(string:
            "http://127.0.0.1:56587/image?u=https%3A%2F%2Fcdn.example%2F01.jpg&h=Referer%3Ahttps%3A%2F%2Fexample.com%2F"
        ))
        let page = HelperImagePage(url: existingURL.absoluteString, headers: [:])

        let result = ImageProxyURLBuilder.url(baseURL: baseURL, for: page)

        XCTAssertEqual(result, existingURL)
    }

    func testRawPageIsWrappedExactlyOnceWithItsHeaders() throws {
        let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:56587"))
        let page = HelperImagePage(
            url: "https://cdn.example/01.jpg",
            headers: ["Referer": "https://example.com/"]
        )

        let result = try XCTUnwrap(ImageProxyURLBuilder.url(baseURL: baseURL, for: page))
        let components = try XCTUnwrap(URLComponents(url: result, resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.path, "/image")
        XCTAssertEqual(components.queryItems?.filter { $0.name == "u" }.map(\.value), [page.url])
        XCTAssertEqual(
            components.queryItems?.filter { $0.name == "h" }.map(\.value),
            ["Referer:https://example.com/"]
        )
    }

    func testLoopbackURLFromAnotherPortIsNotTrustedAsThisHelper() throws {
        let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:56587"))
        let foreignURL = "http://127.0.0.1:56588/image?u=https%3A%2F%2Fcdn.example%2F01.jpg"
        let page = HelperImagePage(url: foreignURL, headers: [:])

        let result = try XCTUnwrap(ImageProxyURLBuilder.url(baseURL: baseURL, for: page))
        let components = try XCTUnwrap(URLComponents(url: result, resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.port, 56587)
        XCTAssertEqual(components.path, "/image")
        XCTAssertEqual(components.queryItems?.first { $0.name == "u" }?.value, foreignURL)
    }
}
