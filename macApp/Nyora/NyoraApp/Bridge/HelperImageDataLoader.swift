import Foundation

struct HelperImageHTTPResponse: Sendable {
    let data: Data
    let statusCode: Int
}

/// Fetches page bytes through the local helper and performs the same one-shot
/// Cloudflare recovery used by the bridge's JSON API calls.
struct HelperImageDataLoader: Sendable {
    typealias Fetch = @Sendable (URL) async throws -> HelperImageHTTPResponse
    typealias Solve = @Sendable (String) async -> String?
    typealias PostClearance = @Sendable (String, String) async -> Void

    let helperBaseURL: URL
    let fetch: Fetch
    let solve: Solve
    let postClearance: PostClearance

    func data(from url: URL) async throws -> Data {
        let first = try await fetch(url)
        if (200..<300).contains(first.statusCode) {
            return first.data
        }

        let firstError = decodedError(from: first)
        if isTrustedHelperImageURL(url),
           let host = firstError.cloudflareHost,
           let cookieHeader = await solve(host) {
            await postClearance(host, cookieHeader)
            let retry = try await fetch(url)
            guard (200..<300).contains(retry.statusCode) else {
                throw decodedError(from: retry)
            }
            return retry.data
        }
        throw firstError
    }

    private func decodedError(from response: HelperImageHTTPResponse) -> HelperError {
        (try? JSONDecoder().decode(HelperError.self, from: response.data))
            ?? HelperError(error: "HTTP \(response.statusCode)")
    }

    private func isTrustedHelperImageURL(_ url: URL) -> Bool {
        ImageProxyURLBuilder.isHelperImageProxy(url, baseURL: helperBaseURL)
    }
}
