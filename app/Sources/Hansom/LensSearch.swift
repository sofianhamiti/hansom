import Foundation

enum LensSearch {
    static let endpoint = URL(string: "https://lens.google.com/v3/upload")!

    static func open(jpeg: Data, from pid: pid_t) async throws {
        try Task.checkCancellation()
        let browser = try Opener.allowedBrowser(for: endpoint, from: pid)
        guard jpeg.starts(with: [0xFF, 0xD8, 0xFF]) else { throw Refused("Point at the picture again to search with Google Lens.") }

        let result = try await upload(jpeg)
        try Task.checkCancellation()
        // Use the browser checked before the upload. Opener checks its permission again.
        _ = try Opener.open([result], in: browser, inFront: true)
    }

    static func upload(_ jpeg: Data) async throws -> URL {
        let boundary = "Hansom-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration, delegate: StopRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        try Task.checkCancellation()
        let response: URLResponse
        do {
            (_, response) = try await session.upload(for: request, from: multipart(jpeg, boundary: boundary))
        } catch {
            try Task.checkCancellation()
            throw Refused("Could not reach Google Lens. Check your connection and try again.")
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, let result = resultURL(http) else {
            throw Refused("Google Lens did not return an image search. Try again.")
        }
        return result
    }

    static func multipart(_ jpeg: Data, boundary: String) -> Data {
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"encoded_image\"; filename=\"point.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"image_content\"\r\n\r\n\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    /// Google returns a GET destination for the uploaded picture. Its upload form and generic search pages are not results.
    static func resultURL(_ response: HTTPURLResponse) -> URL? {
        guard response.url == endpoint, [302, 303].contains(response.statusCode),
              let location = response.value(forHTTPHeaderField: "Location"),
              let parts = URLComponents(string: location), parts.scheme == "https", parts.port == nil,
              parts.user == nil, parts.password == nil, parts.fragment == nil, parts.percentEncodedPath == "/search"
        else { return nil }

        let sessionKey: String
        switch parts.host {
        case "www.google.com": sessionKey = "vsrid"
        case "lens.google.com": sessionKey = "p"
        default: return nil
        }
        guard parts.queryItems?.contains(where: { $0.name == sessionKey && $0.value?.isEmpty == false }) == true else { return nil }
        return parts.url
    }

    // A 307 or 308 can replay a POST body. Never let URLSession follow even the first redirect.
    private final class StopRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
