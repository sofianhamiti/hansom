import AppKit
import CryptoKit
import Network

/// Signs in to OpenRouter in the browser, so that nobody has to copy a key: it makes one for Hansom.
/// The browser brings a code back to this Mac, which is worth nothing without `verifier` (OAuth with PKCE).
/// It ends when it is let go.
final class SignIn {
    private static let site = "https://openrouter.ai"
    private let verifier = secret(), state = secret()
    private let listener: NWListener
    private let done: (String?) -> Void

    /// `done` gets the key, or nil when it did not work.
    init(done: @escaping (String?) -> Void) throws {
        let only = NWParameters.tcp
        only.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)  // nobody outside this Mac
        (listener, self.done) = (try NWListener(using: only), done)
        listener.newConnectionHandler = { [weak self] in self?.answer($0) }
        listener.stateUpdateHandler = { [weak self] now in
            guard let self else { return }
            if case .failed = now { return done(nil) }
            guard now == .ready, let port = listener.port else { return }
            var page = URLComponents(string: Self.site + "/auth")!
            page.queryItems = [("callback_url", "http://127.0.0.1:\(port)/signed-in"), ("code_challenge", Self.text(Data(SHA256.hash(data: Data(verifier.utf8))))), ("code_challenge_method", "S256"),
                               ("state", state), ("key_label", "Hansom"), ("expiration", "30-days")].map { URLQueryItem(name: $0, value: $1) }
            NSWorkspace.shared.open(page.url!)
        }
        listener.start(queue: .main)
    }

    deinit { listener.cancel() }

    private static func secret() -> String { SymmetricKey(size: .bits256).withUnsafeBytes { text(Data($0)) } }
    private static func text(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// The browser is back. Whoever does not know `state` was not sent by us.
    private func answer(_ browser: NWConnection) {
        browser.start(queue: .main)
        browser.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            let asked = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.flatMap { URLComponents(string: String($0)) }
            let given = { name in asked?.queryItems?.first { $0.name == name }?.value }
            let code = asked?.path == "/signed-in" && given("state") == self?.state ? given("code") : nil
            let words = code == nil ? "The sign-in did not work. Try again in Hansom’s settings." : "Go back to Hansom to finish. You can close this page."
            let page = "<!doctype html><meta charset=utf-8><title>Hansom</title><body style='font:18px -apple-system;text-align:center;margin-top:30vh;color-scheme:light dark'>\(words)"
            let head = "HTTP/1.1 \(code == nil ? "400 Bad Request" : "200 OK")\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n"
            browser.send(content: Data((head + page).utf8), contentContext: .finalMessage, completion: .contentProcessed { _ in browser.cancel() })
            guard let self, let code else { return }
            listener.newConnectionHandler = nil  // once
            exchange(code)
        }
    }

    private func exchange(_ code: String) {
        var ask = URLRequest(url: URL(string: Self.site + "/api/v1/auth/keys")!)
        ask.httpMethod = "POST"
        ask.setValue("application/json", forHTTPHeaderField: "Content-Type")
        ask.httpBody = try? JSONEncoder().encode(["code": code, "code_verifier": verifier, "code_challenge_method": "S256"])
        URLSession(configuration: .ephemeral).dataTask(with: ask) { [weak self] data, _, _ in
            let said = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            DispatchQueue.main.async { self?.done(said?["key"] as? String) }
        }.resume()
    }
}
