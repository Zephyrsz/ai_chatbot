import Foundation

enum LingxSession {
    static let origin = URL(string: "https://lingx.cn")!
    static let transport = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    static let retryableCloseCodes: Set<Int> = [0, 1001, 1006, 1008, 1011, 1013, 4001]
    private static let path = "/api/open/v1/audio/full-assistant/sessions"

    struct Ticket {
        let sessionID: String
        let url: URL
    }

    static func ticket(key: String, userID: String, voice: String, sessionID: String?) async throws -> Ticket {
        var url = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
        url.path = path
        var body: Data?
        if let sessionID {
            url.path += "/\(sessionID)/ticket"
            url.queryItems = [.init(name: "externalUserId", value: userID)]
        } else {
            var payload = ["externalUserId": userID]
            if !voice.isEmpty { payload["voiceCode"] = voice }
            body = try JSONEncoder().encode(payload)
        }
        var request = URLRequest(url: url.url!, timeoutInterval: 10)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }

        let (bytes, response) = try await transport.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw VoiceError.message("LingX session request failed (HTTP \(status)).")
        }
        return try decodeTicket(bytes, expectedID: sessionID)
    }

    static func decodeTicket(_ bytes: Data, expectedID: String?) throws -> Ticket {
        let result = try? JSONDecoder().decode(Envelope.self, from: bytes)
        guard result?.code == 0, let data = result?.data,
              data.sessionId.range(of: "^[0-9]+$", options: .regularExpression) != nil,
              expectedID == nil || data.sessionId == expectedID,
              !data.ticket.isEmpty,
              let pathComponents = URLComponents(string: data.wsUrl),
              pathComponents.scheme == nil, pathComponents.host == nil,
              pathComponents.path == "\(path)/\(data.sessionId)/ws" else {
            throw VoiceError.message("LingX returned an invalid session ticket.")
        }
        var socket = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
        socket.scheme = "wss"
        socket.path = pathComponents.path
        socket.queryItems = [.init(name: "ticket", value: data.ticket)]
        return Ticket(sessionID: data.sessionId, url: socket.url!)
    }

    private struct Envelope: Decodable {
        let code: Int
        let data: Payload?
    }

    private struct Payload: Decodable {
        let sessionId: String
        let wsUrl: String
        let ticket: String

        init(from decoder: Decoder) throws {
            enum Key: String, CodingKey { case sessionId, wsUrl, ticket }
            let fields = try decoder.container(keyedBy: Key.self)
            sessionId = try (try? fields.decode(String.self, forKey: .sessionId))
                ?? String(fields.decode(UInt64.self, forKey: .sessionId))
            wsUrl = try fields.decode(String.self, forKey: .wsUrl)
            ticket = try fields.decode(String.self, forKey: .ticket)
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
