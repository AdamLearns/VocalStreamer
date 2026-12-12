import Foundation
import Testing

@testable import VocalStreamerCore

struct BotTests {
    @Test func originalBotNeedsExplicitOptIn() throws {
        #expect(throws: BotError.invalidAddress) {
            try Bot(address: Bot.originalAddress, allowPlaintext: false, password: "fixture")
        }
        let bot = try Bot(address: Bot.originalAddress, allowPlaintext: true, password: "fixture")
        let request = try bot.request(for: "code jam")
        #expect(request.url?.absoluteString == Bot.originalAddress)
        #expect(request.httpMethod == "POST")
        let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
        #expect(body == ["password": "fixture", "query": "code jam"])
    }

    @Test(arguments: [
        "http://example.org", "http://minipc.example.org:3001/run-fuzzy-command",
        "https://example.org/?secret=value", "https://user@example.org", "file:///tmp",
    ])
    func disallowUnknownPlaintextHostsAndCredentialsInURLs(_ address: String) {
        #expect(throws: BotError.invalidAddress) {
            try Bot(address: address, allowPlaintext: true, password: "fixture")
        }
    }

    @Test func allowsHTTPS() throws {
        _ = try Bot(address: "https://example.org/run-fuzzy-command", allowPlaintext: false, password: "fixture")
    }
}
