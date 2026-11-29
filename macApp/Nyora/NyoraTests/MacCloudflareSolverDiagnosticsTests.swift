import XCTest
@testable import NyoraApp

final class MacCloudflareSolverDiagnosticsTests: XCTestCase {
    func testSolveResultDiagnosticNeverContainsCookieValues() {
        let secret = "cf_clearance=top-secret; __cf_bm=also-secret"

        let message = MacCloudflareSolver.solveResultDiagnostic(
            host: "protected.example",
            clearanceHeader: secret
        )

        XCTAssertEqual(message, "solve after close host=protected.example result=clearance")
        XCTAssertFalse(message.contains("top-secret"))
        XCTAssertFalse(message.contains("cf_clearance"))
    }

    func testRelayFailureDiagnosticNeverContainsTheFullURL() {
        let error = NSError(
            domain: "WebKitErrorDomain",
            code: 102,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "Failed https://protected.example/private/chapter?token=top-secret",
            ]
        )

        let message = MacCloudflareSolver.relayFailureDiagnostic(
            host: "protected.example",
            error: error
        )

        XCTAssertEqual(
            message,
            "relay fetch JS error host=protected.example domain=WebKitErrorDomain code=102"
        )
        XCTAssertFalse(message.contains("/private/chapter"))
        XCTAssertFalse(message.contains("top-secret"))
    }

    func testHelperRequestDiagnosticNeverContainsRequestIdentifiers() {
        let secret = "private-chapter-token"

        let message = NyoraHelperBridge.requestDiagnosticLabel(
            method: "GET",
            path: "/manga/pages/\(secret)?source=data%3Aporncomic18&url=https%3A%2F%2Fexample.test%2F\(secret)"
        )

        XCTAssertEqual(message, "GET /manga/pages")
        XCTAssertFalse(message.contains(secret))
        XCTAssertFalse(message.contains("porncomic18"))
        XCTAssertFalse(message.contains("url="))
    }
}
