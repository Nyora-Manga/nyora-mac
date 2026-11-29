import XCTest
@testable import NyoraApp

final class NyoraHelperBridgeURLTests: XCTestCase {
    func testRequestURLKeepsQueryOutOfTheHelperRoute() throws {
        let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8765"))

        let url = try XCTUnwrap(
            NyoraHelperBridge.requestURL(
                baseURL: baseURL,
                path: "/sources/install?id=data%3Aporncomic18"
            )
        )
        let components = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false)
        )

        XCTAssertEqual(components.percentEncodedPath, "/sources/install")
        XCTAssertEqual(components.percentEncodedQuery, "id=data%3Aporncomic18")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "id", value: "data:porncomic18")])
    }

    func testDetailsRequestKeepsNestedMangaURLInOneQueryValue() throws {
        let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8765"))
        let mangaURL = "https://example.test/series/title?id=1&lang=en"

        let url = try XCTUnwrap(
            NyoraHelperBridge.requestURL(
                baseURL: baseURL,
                path: "/manga/details?id=data%3Aporncomic18&url=\(mangaURL.urlEscaped)"
            )
        )
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))

        XCTAssertEqual(
            components.percentEncodedQuery,
            "id=data%3Aporncomic18&url=https%3A%2F%2Fexample.test%2Fseries%2Ftitle%3Fid%3D1%26lang%3Den"
        )
        XCTAssertEqual(
            components.queryItems,
            [
                URLQueryItem(name: "id", value: "data:porncomic18"),
                URLQueryItem(name: "url", value: mangaURL),
            ]
        )
    }

    func testPagesRequestKeepsNestedChapterURLInOneQueryValue() throws {
        let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8765"))
        let chapterURL = "https://example.test/chapter/1?id=1&lang=en"

        let url = try XCTUnwrap(
            NyoraHelperBridge.requestURL(
                baseURL: baseURL,
                path: "/manga/pages?id=data%3Aporncomic18&url=\(chapterURL.urlEscaped)"
            )
        )
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))

        XCTAssertEqual(
            components.percentEncodedQuery,
            "id=data%3Aporncomic18&url=https%3A%2F%2Fexample.test%2Fchapter%2F1%3Fid%3D1%26lang%3Den"
        )
        XCTAssertEqual(
            components.queryItems,
            [
                URLQueryItem(name: "id", value: "data:porncomic18"),
                URLQueryItem(name: "url", value: chapterURL),
            ]
        )
    }

    func testSearchRequestKeepsReservedCharactersInOneQueryValue() throws {
        let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8765"))
        let query = "a+b & c=d"

        let url = try XCTUnwrap(
            NyoraHelperBridge.requestURL(
                baseURL: baseURL,
                path: "/sources/search?id=data%3Aporncomic18&q=\(query.urlEscaped)&page=1"
            )
        )
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))

        XCTAssertEqual(
            components.percentEncodedQuery,
            "id=data%3Aporncomic18&q=a%2Bb%20%26%20c%3Dd&page=1"
        )
        XCTAssertEqual(
            components.queryItems,
            [
                URLQueryItem(name: "id", value: "data:porncomic18"),
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "page", value: "1"),
            ]
        )
    }
}
