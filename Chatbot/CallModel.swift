import AVFoundation
import SwiftUI

enum VoiceError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): text }
    }
}

enum Provider: String, CaseIterable, Identifiable {
    case doubao, qwen, lingx
    var id: String { rawValue }
    func label(_ english: Bool) -> String {
        switch self {
        case .doubao: english ? "Doubao" : "豆包"
        case .qwen: english ? "Qwen" : "通义千问"
        case .lingx: english ? "LingX" : "聆芯"
        }
    }
}

struct RelayConfig: Decodable {
    struct Profile: Decodable {
        let ready: Bool
        let model: String
        let speaker: String
        let instructions: String
        let endpointHost: String
    }
    let providers: [String: Profile]
    let asrFormat: String
    let ttsFormat: String
    let inputRate: Int
    let outputRate: Int
    let searchEnabled: Bool
}

struct Turn: Identifiable {
    enum Role: String { case user, assistant, note }
    let id: String
    let role: Role
    var text = ""
    var pcm = Data()
    var pending = true
}

@MainActor
final class CallModel: ObservableObject {
    enum Phase { case idle, connecting, live, closing }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var config: RelayConfig? = DirectProvider.config
    @Published private(set) var turns: [Turn] = []
    @Published private(set) var logs: [String] = []
    @Published private(set) var micLevel = 0.0
    @Published private(set) var speaking = false
    @Published private(set) var listening = false
    @Published private(set) var sessionID = ""
    @Published private(set) var queuePosition: Int?
    @AppStorage("lingxExternalUserID") private var lingxUserID = ""
    @Published private(set) var replayID: String?
    @Published var error: String?

    private let audio = VoiceAudio()
    private var socket: URLSessionWebSocketTask?
    private var worker: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var sender: AsyncStream<Data>.Continuation?
    private var microphoneFrames: AsyncStream<(Data, Double)>.Continuation?
    private var microphoneWatchdog: Task<Void, Never>?
    private var replay: AVAudioPlayer?
    private var replacing = false
    private var callID = UUID()
    private var userID: String?
    private var userItemIDs: [String: String] = [:]
    private var microphoneLeadIn = Data()
    private var speechFrames = 0
    private var quietFrames = 0
    private var receivedMicrophoneFrame = false
    private var assistantID: String?
    private var interruptedResponses: Set<String> = []
    private var lingxEventIDs: Set<String> = []
    private var serial = 0
    private var activeProvider = Provider.doubao
    private var greeting = ""
    private var echoCancellation = true
    private var connectedRelay: URL?

    func refresh(_ address: String) async {
        if address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            config = DirectProvider.config
            return
        }
        do {
            let relay = try relayURL(address)
            let result = try await fetchConfig(relay)
            try Task.checkCancellation()
            config = result
        } catch {
            if !Task.isCancelled { config = nil }
        }
    }

    func start(address: String, provider: Provider, model: String, speaker: String,
               instructions: String, greeting: String, echoCancellation: Bool) {
        guard phase == .idle else { return }
        finish()
        error = nil
        logs = []
        phase = .connecting
        activeProvider = provider
        self.greeting = greeting
        self.echoCancellation = echoCancellation
        let id = callID
        worker = Task {
            do {
                let relay: URL?
                let config: RelayConfig
                if address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    relay = nil
                    config = DirectProvider.config
                } else {
                    let url = try relayURL(address)
                    relay = url
                    config = try await fetchConfig(url)
                }
                try Task.checkCancellation()
                self.config = config
                if relay == nil, config.providers[provider.rawValue]?.ready != true {
                    throw VoiceError.message("The selected provider is missing its local configuration.")
                }
                guard let profile = config.providers[provider.rawValue], profile.ready else {
                    throw VoiceError.message("The selected provider is unavailable. Check the relay configuration.")
                }
                guard provider == .lingx || (config.inputRate == 16_000 && config.outputRate == 24_000
                      && config.asrFormat == "pcm" && ["pcm", "pcm_s16le"].contains(config.ttsFormat)) else {
                    throw VoiceError.message("The relay must use 16 kHz PCM input and 24 kHz PCM output.")
                }
                guard await AVAudioApplication.requestRecordPermission() else {
                    throw VoiceError.message("Allow microphone access in Settings to start a call.")
                }
                try Task.checkCancellation()
                connectedRelay = relay
                if provider == .lingx {
                    try await runLingx(relay: relay, voice: speaker.isEmpty ? profile.speaker : speaker, id: id)
                    if callID == id { finish() }
                    return
                }
                let selectedModel = model.isEmpty ? profile.model : model
                let request: URLRequest
                if let relay {
                    var components = URLComponents(url: relay.appending(path: "duplex"), resolvingAgainstBaseURL: false)!
                    components.scheme = relay.scheme == "https" ? "wss" : "ws"
                    components.queryItems = [.init(name: "provider", value: provider.rawValue)]
                    request = URLRequest(url: components.url!)
                } else {
                    guard let direct = DirectProvider.profiles[provider.rawValue] else {
                        throw VoiceError.message("The selected provider is missing its local configuration.")
                    }
                    request = direct.request(for: provider)
                }
                let socket = URLSession.shared.webSocketTask(with: request)
                self.socket = socket
                socket.resume()
                startTimeout(id, seconds: 15)
                let voice = speaker.isEmpty ? profile.speaker : speaker
                let prompt = instructions.isEmpty ? profile.instructions : instructions
                if provider == .qwen {
                    try await send([
                        "type": "session.update",
                        "session": [
                            "modalities": ["text", "audio"], "voice": voice, "instructions": prompt,
                            "turn_detection": ["type": "server_vad", "threshold": 0.5, "silence_duration_ms": 500]
                        ]
                    ], through: socket)
                    try startAudio(socket, id)
                } else {
                    try await send(try doubaoEvent(model: selectedModel, voice: voice, prompt: prompt,
                                                   format: config.ttsFormat), through: socket)
                }
                try await receiveEvents(socket, id: id)
            } catch {
                if callID == id {
                    if phase != .closing { self.error = error.localizedDescription }
                    finish()
                }
            }
        }
    }

    private func receiveEvents(_ socket: URLSessionWebSocketTask, id: UUID) async throws {
        while !Task.isCancelled, self.socket === socket {
            let message = try await socket.receive()
            try Task.checkCancellation()
            let data: Data
            switch message {
            case .string(let string): data = Data(string.utf8)
            case .data(let bytes): data = bytes
            @unknown default: continue
            }
            guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            try await handle(event, socket: socket, id: id)
        }
    }

    private func runLingx(relay: URL?, voice: String, id: UUID) async throws {
        let voiceCode = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard voiceCode.count <= 64 else {
            throw VoiceError.message("LingX voice codes can contain up to 64 characters.")
        }
        if lingxUserID.isEmpty { lingxUserID = "ios." + UUID().uuidString.lowercased() }
        let userID = lingxUserID
        var ticketSessionID: String?
        for attempt in 0...1 {
            let connection: URLSessionWebSocketTask
            if let relay {
                var url = URLComponents(url: relay.appending(path: "duplex"), resolvingAgainstBaseURL: false)!
                url.scheme = relay.scheme == "https" ? "wss" : "ws"
                url.queryItems = [.init(name: "provider", value: "lingx"), .init(name: "externalUserId", value: userID)]
                if !voiceCode.isEmpty { url.queryItems?.append(.init(name: "voiceCode", value: voiceCode)) }
                connection = URLSession.shared.webSocketTask(with: url.url!)
            } else {
                guard let profile = DirectProvider.profiles[Provider.lingx.rawValue] else {
                    throw VoiceError.message("The selected provider is missing its local configuration.")
                }
                let ticket = try await LingxSession.ticket(key: profile.apiKey, userID: userID,
                                                           voice: voiceCode, sessionID: ticketSessionID)
                ticketSessionID = ticket.sessionID
                sessionID = ticket.sessionID
                connection = LingxSession.transport.webSocketTask(with: ticket.url)
            }
            try Task.checkCancellation()
            socket = connection
            connection.resume()
            startTimeout(id, seconds: 25)
            do {
                try await receiveEvents(connection, id: id)
                return
            } catch {
                try Task.checkCancellation()
                guard phase != .closing else { return }
                let code = connection.closeCode.rawValue
                if code == 1000 { return }
                if let voiceError = error as? VoiceError { throw voiceError }
                guard relay == nil, attempt == 0, LingxSession.retryableCloseCodes.contains(code) else {
                    throw VoiceError.message("LingX disconnected (WebSocket \(code)).")
                }
                prepareLingxReconnect()
                connection.cancel(with: .goingAway, reason: nil)
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func prepareLingxReconnect() {
        timeout?.cancel()
        microphoneWatchdog?.cancel()
        sender?.finish()
        microphoneFrames?.finish()
        audio.stop()
        endUserCapture()
        userID = nil
        assistantID = nil
        microphoneLeadIn.removeAll()
        receivedMicrophoneFrame = false
        micLevel = 0
        speaking = false
        queuePosition = nil
        phase = .connecting
        log("LingX reconnecting")
    }

    func hangUp() {
        guard phase != .idle, phase != .closing else { return }
        guard phase == .live, activeProvider != .qwen, let socket else {
            finish()
            return
        }
        phase = .closing
        sender?.finish()
        microphoneFrames?.finish()
        audio.stop()
        micLevel = 0
        speaking = false
        listening = false
        let id = callID
        startTimeout(id, seconds: 3)
        Task {
            do { try await send(["type": "session.close", "event_id": nextEventID()], through: socket) }
            catch { if callID == id { finish() } }
        }
    }

    func finish() {
        callID = UUID()
        worker?.cancel()
        worker = nil
        timeout?.cancel()
        timeout = nil
        microphoneWatchdog?.cancel()
        microphoneWatchdog = nil
        sender?.finish()
        sender = nil
        microphoneFrames?.finish()
        microphoneFrames = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        audio.stop()
        stopReplay()
        phase = .idle
        micLevel = 0
        speaking = false
        listening = false
        replacing = false
        userID = nil
        userItemIDs.removeAll()
        microphoneLeadIn.removeAll()
        speechFrames = 0
        quietFrames = 0
        receivedMicrophoneFrame = false
        assistantID = nil
        interruptedResponses.removeAll()
        lingxEventIDs.removeAll()
        queuePosition = nil
        sessionID = ""
        serial = 0
        for index in turns.indices { turns[index].pending = false }
    }

    func replace(_ text: String) {
        guard phase == .live, activeProvider == .doubao, !replacing, let socket else { return }
        let events = speechEvents(text, prefix: "speech_text_buffer.replacement")
        guard !events.isEmpty else { return }
        replacing = true
        let id = callID
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard callID == id, phase == .live else { return }
            do { for event in events { try await send(event, through: socket) } }
            catch {
                guard callID == id else { return }
                self.error = error.localizedDescription
                replacing = false
            }
        }
    }

    func clear() {
        stopReplay()
        turns = []
        logs = []
    }

    func replayTurn(_ turn: Turn) {
        guard phase == .idle else { return }
        if replayID == turn.id { stopReplay(); return }
        stopReplay()
        let rate = turn.role == .user ? 16_000 : 24_000
        var wav = Data("RIFF".utf8)
        wav.appendLE(UInt32(turn.pcm.count + 36))
        wav.append(Data("WAVEfmt ".utf8))
        wav.appendLE(UInt32(16))
        wav.appendLE(UInt16(1))
        wav.appendLE(UInt16(1))
        wav.appendLE(UInt32(rate))
        wav.appendLE(UInt32(rate * 2))
        wav.appendLE(UInt16(2))
        wav.appendLE(UInt16(16))
        wav.append(Data("data".utf8))
        wav.appendLE(UInt32(turn.pcm.count))
        wav.append(turn.pcm)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            let player = try AVAudioPlayer(data: wav)
            guard player.play() else { return }
            replay = player
            replayID = turn.id
            Task {
                try? await Task.sleep(for: .seconds(player.duration))
                if replay === player { stopReplay() }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func stopReplay() {
        replay?.stop()
        replay = nil
        replayID = nil
    }

    private func relayURL(_ address: String) throws -> URL {
        guard let parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(parts.scheme ?? ""), parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let url = parts.url else {
            throw VoiceError.message("Enter a valid HTTP or HTTPS relay address in Settings.")
        }
        return url
    }

    private func fetchConfig(_ relay: URL) async throws -> RelayConfig {
        let request = URLRequest(url: relay.appending(path: "api/config"), timeoutInterval: 8)
        let (bytes, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw VoiceError.message("The relay did not return its configuration.")
        }
        return try JSONDecoder().decode(RelayConfig.self, from: bytes)
    }

    private func startTimeout(_ id: UUID, seconds: Int) {
        timeout?.cancel()
        timeout = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard callID == id else { return }
            if phase == .connecting {
                error = activeProvider == .lingx ? "LingX did not become ready in time."
                    : "The voice session timed out. Check the relay and try again."
            }
            finish()
        }
    }

    private func startAudio(_ socket: URLSessionWebSocketTask, _ id: UUID) throws {
        guard phase == .connecting, callID == id else { return }
        let (capturedFrames, capture) = AsyncStream<(Data, Double)>.makeStream(bufferingPolicy: .bufferingNewest(30))
        let (outgoingFrames, outgoing) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(30))
        microphoneFrames = capture
        sender = outgoing
        let onFrame: (Data, Double) -> Void = { data, level in
            capture.yield((data, level))
            outgoing.yield(data)
        }
        try audio.start(echoCancellation: echoCancellation, frame: onFrame)
        phase = .live
        timeout?.cancel()
        microphoneWatchdog = Task {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard callID == id, phase == .live, !receivedMicrophoneFrame else { return }
            if echoCancellation {
                log("No microphone frames with voice processing. Retrying with standard input.")
                audio.stop()
                speaking = false
                do {
                    try audio.start(echoCancellation: false, frame: onFrame)
                    try await Task.sleep(for: .seconds(3))
                } catch is CancellationError {
                    return
                } catch {
                    self.error = error.localizedDescription
                    finish()
                    return
                }
                guard callID == id, phase == .live, !receivedMicrophoneFrame else { return }
            }
            error = "The app could not start microphone capture on the current audio route."
            finish()
        }
        Task {
            for await (frame, level) in capturedFrames {
                guard callID == id, phase == .live, self.socket === socket else { return }
                captureMicrophone(frame, level: level)
            }
        }
        Task {
            do {
                var packet = Data()
                for await frame in outgoingFrames {
                    guard callID == id, phase == .live, self.socket === socket else { return }
                    packet.append(frame)
                    if activeProvider == .lingx, packet.count < 3_200 { continue }
                    let encoded = packet.base64EncodedString()
                    packet.removeAll(keepingCapacity: true)
                    try await send(["type": "input_audio_buffer.append", "audio": encoded],
                                   through: socket, logged: false)
                }
            } catch {
                guard callID == id, phase == .live, self.socket === socket else { return }
                if activeProvider == .lingx { return } // The receive loop handles socket closure.
                self.error = error.localizedDescription
                finish()
            }
        }
    }

    private func captureMicrophone(_ frame: Data, level: Double) {
        if !receivedMicrophoneFrame {
            receivedMicrophoneFrame = true
            microphoneWatchdog?.cancel()
            log("Microphone capture started · 16 kHz PCM")
        }
        micLevel = max(level, micLevel * 0.85)
        // Each frame covers 20 ms. Keep a short lead-in and require sustained
        // input so a tap or isolated noise does not start a history entry.
        let hasVoice = level >= 0.035
        if listening, let userID {
            updateTurn(.user, userID) { $0.pcm.append(frame) }
            quietFrames = hasVoice ? 0 : quietFrames + 1
            if quietFrames >= 30 { endUserCapture() }
            return
        }
        microphoneLeadIn.append(frame)
        let excess = microphoneLeadIn.count - 16_000
        if excess > 0 { microphoneLeadIn.removeFirst(excess) }
        speechFrames = hasVoice && !speaking ? speechFrames + 1 : 0
        if speechFrames >= 3 { beginUserCapture() }
    }

    private func beginUserCapture(item: String? = nil) {
        let key = item ?? UUID().uuidString
        userID = key
        listening = true
        speechFrames = 0
        quietFrames = 0
        updateTurn(.user, key) { $0.pcm.append(microphoneLeadIn) }
        microphoneLeadIn.removeAll(keepingCapacity: true)
    }

    private func endUserCapture() {
        listening = false
        speechFrames = 0
        quietFrames = 0
        if let userID { updateTurn(.user, userID) { $0.pending = false } }
    }

    private func nextEventID() -> String {
        serial += 1
        return "event_\(serial)"
    }

    private func doubaoEvent(model: String, voice: String, prompt: String, format: String) throws -> [String: Any] {
        guard let url = Bundle.main.url(forResource: "DoubaoSession", withExtension: "json"),
              var event = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              var session = event["session"] as? [String: Any] else {
            throw VoiceError.message("The Doubao session template is missing.")
        }
        event["event_id"] = nextEventID()
        session["id"] = callID.uuidString
        session["model"] = model
        session["instructions"] = prompt
        session["audio"] = [
            "input": ["format": ["type": "pcm", "rate": 16_000]],
            "output": ["format": ["type": format, "rate": 24_000], "voice": voice]
        ]
        event["session"] = session
        return event
    }

    private func speechEvents(_ text: String, prefix: String) -> [[String: Any]] {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let speechID = UUID().uuidString
        return lines.enumerated().map { index, line in
            ["type": prefix + (index == lines.count - 1 ? ".commit" : ".append"),
             "event_id": nextEventID(), "speech_id": speechID, "text": line]
        }
    }

    private func send(_ event: [String: Any], through socket: URLSessionWebSocketTask,
                      logged: Bool = true) async throws {
        let bytes = try JSONSerialization.data(withJSONObject: event)
        try await socket.send(.string(String(decoding: bytes, as: UTF8.self)))
        if logged, self.socket === socket { log("→ " + (event["type"] as? String ?? "")) }
    }

    private func handle(_ event: [String: Any], socket: URLSessionWebSocketTask, id: UUID) async throws {
        let type = event["type"] as? String ?? ""
        let item = event["item_id"] as? String
        let response = event["response_id"] as? String
        let delta = event["delta"] as? String ?? ""
        let transcript = event["transcript"] as? String ?? event["text"] as? String ?? ""
        if activeProvider == .lingx, let eventID = event["event_id"] as? String,
           !eventID.isEmpty, !lingxEventIDs.insert(eventID).inserted { return }
        if !type.isEmpty, !type.hasSuffix("audio.delta") { log("← " + type) }
        switch type {
        case "session.created", "session.updated":
            if let session = event["session"] as? [String: Any] {
                sessionID = session["id"] as? String ?? sessionID
            }
            if activeProvider == .lingx, type == "session.updated", phase == .connecting {
                queuePosition = nil
                try startAudio(socket, id)
            }
            if activeProvider == .doubao, phase == .connecting {
                for event in speechEvents(greeting, prefix: "speech_text_buffer") {
                    try await send(event, through: socket)
                }
                try startAudio(socket, id)
            }
        case "session.closed":
            finish()
        case "lingx.reconnecting" where activeProvider == .lingx && phase != .closing:
            prepareLingxReconnect()
            startTimeout(id, seconds: 15)
        case "harness.line.queued" where activeProvider == .lingx && phase == .connecting:
            queuePosition = event["position"] as? Int
            startTimeout(id, seconds: 60)
        case "harness.transcript.partial" where activeProvider == .lingx && phase == .live:
            guard event["role"] as? String == "user", !transcript.isEmpty else { return }
            if userID == nil { beginUserCapture() }
            if let userID { updateTurn(.user, userID) { $0.text = transcript } }
        case "harness.playback.clear", "response.done":
            guard activeProvider == .lingx else { return }
            let details = event["response"] as? [String: Any]
            let key = response ?? details?["id"] as? String
            if type == "harness.playback.clear" || details?["status"] as? String == "cancelled" {
                if let key = key ?? assistantID { interruptedResponses.insert(key) }
                if key == nil || key == assistantID {
                    audio.flush()
                    speaking = false
                }
            }
            if let key = key ?? assistantID, let index = turns.lastIndex(where: {
                $0.id == Turn.Role.assistant.rawValue + ":" + callID.uuidString + ":" + key
            }) {
                turns[index].pending = false
            }
        case "input_audio_buffer.speech_started", "conversation.item.input_audio_transcription.started":
            let knownTurn = item.flatMap { userItemIDs[$0] }
            let previousTurnHasServerID = userID.map { userItemIDs.values.contains($0) } ?? false
            if userID == nil || (!listening && item != nil && knownTurn == nil && previousTurnHasServerID) {
                beginUserCapture(item: item)
            }
            if let item, let userID, knownTurn == nil { userItemIDs[item] = userID }
            if activeProvider != .lingx {
                assistantID = nil
                audio.flush()
                speaking = false
            }
        case "input_audio_buffer.speech_stopped":
            let key = item.flatMap { userItemIDs[$0] } ?? userID
            if key == userID { endUserCapture() }
        case "conversation.item.input_audio_transcription.delta", "conversation.item.input_audio_transcription.completed":
            let key = item.flatMap { userItemIDs[$0] } ?? userID ?? item ?? UUID().uuidString
            if let item { userItemIDs[item] = key }
            let done = type.hasSuffix(".completed")
            updateTurn(.user, key) {
                if !transcript.isEmpty { $0.text = transcript } else { $0.text += delta }
                $0.pending = !done
            }
            if done, userID == key { endUserCapture(); userID = nil }
        case "conversation.item.input_audio_transcription.failed":
            let key = item.flatMap { userItemIDs[$0] } ?? userID
            if let key {
                updateTurn(.user, key) { $0.pending = false }
            }
            if userID == key { endUserCapture(); userID = nil }
            updateTurn(.note, UUID().uuidString) {
                $0.text = (event["error"] as? [String: Any])?["message"] as? String ?? "Transcription failed."
                $0.pending = false
            }
        case "response.created":
            if activeProvider != .lingx { assistantID = nil }
        case "response.output_text.delta", "response.audio_transcript.delta",
             "response.output_text.done", "response.audio_transcript.done":
            let key = response ?? item ?? assistantID ?? UUID().uuidString
            assistantID = key
            updateTurn(.assistant, key) {
                if !transcript.isEmpty { $0.text = transcript } else { $0.text += delta }
                $0.pending = !type.hasSuffix(".done")
            }
        case "response.output_audio.started":
            if replacing, ["chat_tts_text", "external_rag"].contains(event["tts_type"] as? String ?? "") {
                audio.flush()
                replacing = false
            }
        case "response.output_audio.delta", "response.audio.delta":
            guard phase == .live, !replacing,
                  let bytes = Data(base64Encoded: event["audio"] as? String ?? delta), !bytes.isEmpty else { return }
            let key = response ?? item ?? assistantID ?? UUID().uuidString
            assistantID = key
            guard !interruptedResponses.contains(key) else { return }
            updateTurn(.assistant, key) { $0.pcm.append(bytes) }
            audio.play(bytes) { [weak self] in
                guard let self else { return }
                self.speaking = self.audio.queued > 0
            }
            speaking = audio.queued > 0
        case "response.output_audio.done", "response.audio.done":
            if let key = assistantID {
                updateTurn(.assistant, key) { $0.pending = false }
            }
        case "response.function_call_arguments.done":
            if let items = event["items"] as? [[String: Any]], !items.isEmpty {
                let relay = connectedRelay
                Task { await answerTools(items, relay: relay, socket: socket, id: id) }
            }
        case "error", "":
            let message = (event["error"] as? [String: Any])?["message"] as? String
                ?? event["error"] as? String ?? event["message"] as? String ?? event["code"] as? String
            if activeProvider == .lingx {
                let code = (event["error"] as? [String: Any])?["code"] as? String ?? event["code"] as? String
                if phase != .closing, ["not_ready", "unsupported_field", "invalid_voice", "voice_failed", "invalid_event"].contains(code ?? "") {
                    if let message { self.error = message }
                    return
                }
                let rawCode = event["code"] ?? (event["error"] as? [String: Any])?["code"]
                if let closeCode = rawCode as? Int, LingxSession.retryableCloseCodes.contains(closeCode) {
                    return // Wait for the matching WebSocket close.
                }
                if code == "session_update_timeout" {
                    return // The server follows these errors with a close code.
                }
            }
            if let message { throw VoiceError.message(message) }
            if type == "error" { throw VoiceError.message("The voice service returned an error.") }
        default: break
        }
    }

    private func answerTools(_ items: [[String: Any]], relay: URL?,
                             socket: URLSessionWebSocketTask, id: UUID) async {
        var outputs: [[String: Any]] = []
        var notes: [String] = []
        for item in items {
            guard callID == id, phase == .live else { return }
            let name = item["name"] as? String ?? ""
            let result: String
            switch name {
            case "detect_exit_intent": result = "退出成功"
            case "volc_search", "Search":
                if let relay {
                    let arguments = item["arguments"]
                    let encoded = arguments.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) }
                    let argumentText = arguments as? String ?? encoded.map { String(decoding: $0, as: UTF8.self) } ?? ""
                    result = await search(relay, arguments: argumentText)
                } else {
                    result = "当前为直连模式，联网搜索需要使用代理。"
                }
            default: result = "\(name)工具未注册"
            }
            outputs.append(["type": "message", "role": "tool", "call_id": item["call_id"] as? String ?? "",
                            "content": [["type": "input_text", "text": result]]])
            notes.append("\(name) · \(result)")
        }
        guard callID == id, phase == .live else { return }
        do {
            try await send(["type": "conversation.item.create", "event_id": nextEventID(), "items": outputs],
                           through: socket)
            guard callID == id else { return }
            updateTurn(.note, UUID().uuidString) { $0.text = notes.joined(separator: "\n"); $0.pending = false }
        } catch {
            if callID == id { self.error = error.localizedDescription }
        }
    }

    private func search(_ relay: URL, arguments: String) async -> String {
        var request = URLRequest(url: relay.appending(path: "api/search"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["arguments": arguments])
        if let (data, _) = try? await URLSession.shared.data(for: request),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = object["text"] as? String { return text }
        return "volc_search工具调用失败"
    }

    private func updateTurn(_ role: Turn.Role, _ id: String, change: (inout Turn) -> Void) {
        let key = role.rawValue + ":" + callID.uuidString + ":" + id
        if let index = turns.lastIndex(where: { $0.id == key }) {
            change(&turns[index])
        } else {
            var turn = Turn(id: key, role: role)
            change(&turn)
            turns.append(turn)
        }
    }

    private func log(_ message: String) {
        logs.append(message)
        if logs.count > 200 { logs.removeFirst(logs.count - 200) }
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}
