import Foundation

public enum BotError: LocalizedError {
    case invalidAddress, rejected

    public var errorDescription: String? {
        switch self {
        case .invalidAddress:
            "Enter an HTTPS bot URL or explicitly allow the original minipc address."
        case .rejected:
            "Abbott rejected the command. Check the bot address and password."
        }
    }
}

public struct Bot: Sendable {
    public static let originalAddress = "http://minipc:3001/run-fuzzy-command"
    private let url: URL
    private let password: String

    public init(address: String, allowPlaintext: Bool, password: String) throws {
        guard let url = URL(string: address, encodingInvalidCharacters: false),
            let host = url.host(), !host.isEmpty,
            url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
            url.scheme == "https" || (allowPlaintext && address == Self.originalAddress)
        else { throw BotError.invalidAddress }

        self.url = url
        self.password = password
    }

    func request(for query: String) throws -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["query": query, "password": password])
        return request
    }

    public func send(_ query: String) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 6
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (_, response) = try await session.data(for: request(for: query))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw BotError.rejected }
    }
}

// A 307 or 308 redirect would otherwise forward the password in the POST body.
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
