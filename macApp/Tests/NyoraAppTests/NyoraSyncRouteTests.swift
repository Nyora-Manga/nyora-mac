import Foundation
import Testing
@testable import NyoraApp

struct NyoraSyncRouteTests {
    @Test
    func credentialsRemainQueryValuesInsteadOfBecomingPartOfTheRequestPath() throws {
        let route = NyoraSyncRoute.signIn(
            email: "reader+mac@example.com",
            password: "manga&night=forever"
        )
        let base = try #require(URL(string: "http://127.0.0.1:8787"))
        let url = try #require(NyoraHelperEndpoint.url(base: base, route: route))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))

        #expect(url.path == "/nyorasync/signin")
        #expect(
            components.queryItems == [
                URLQueryItem(name: "email", value: "reader+mac@example.com"),
                URLQueryItem(name: "password", value: "manga&night=forever"),
            ]
        )
    }

    @Test
    func registrationUsesTheCanonicalNyoraSyncEndpoint() {
        let route = NyoraSyncRoute.register(email: "new@example.com", password: "secret12")

        #expect(route.path == "/nyorasync/register")
    }
}
