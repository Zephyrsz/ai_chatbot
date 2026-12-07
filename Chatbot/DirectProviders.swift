import Foundation

struct DirectProvider: Decodable {
    let endpoint: URL
    let apiKey: String
    let model: String
    let speaker: String
    let instructions: String

    static let profiles: [String: Self] = {
        var profiles: [String: Self] = [:]
        let doubao = readConfig(.doubao)
        let qwen = readConfig(.qwen)
        let lingx = readConfig(.lingx)
        let instructions = "You are a creative assistant that helps with design tasks."
        if let key = doubao["doubao_key"], !key.isEmpty {
            profiles[Provider.doubao.rawValue] = Self(
                endpoint: URL(string: "wss://openspeech.bytedance.com/api/v3/duplex/realtime/dialogue")!,
                apiKey: key, model: "1.2.6.1",
                speaker: doubao["voice_id"].flatMap { $0.isEmpty ? nil : $0 } ?? "zh_female_xiaohe_jupiter_bigtts",
                instructions: instructions
            )
        }
        if let key = qwen["qwen_key"], !key.isEmpty {
            let model = "qwen-audio-3.1-realtime-flash"
            profiles[Provider.qwen.rawValue] = Self(
                endpoint: URL(string: "wss://cn-beijing.maas.qwencloudapi.com/api-ws/v1/realtime?model=\(model)")!,
                apiKey: key, model: model, speaker: "longanqian_v3.1", instructions: instructions
            )
        }
        if let key = lingx["lingx_key"], !key.isEmpty {
            profiles[Provider.lingx.rawValue] = Self(
                endpoint: LingxSession.origin, apiKey: key, model: "harness",
                speaker: lingx["voice_code"] ?? "", instructions: ""
            )
        }
        if let url = Bundle.main.url(forResource: "LocalProviders", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let legacy = try? JSONDecoder().decode([String: Self].self, from: data) {
            profiles.merge(legacy) { current, _ in current }
        }
        return profiles
    }()

    private static func readConfig(_ provider: Provider) -> [String: String] {
        guard let url = Bundle.main.url(forResource: provider.rawValue, withExtension: "cfg"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !key.hasPrefix("#") else { continue }
            var value = parts[1].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let quote = value.first, quote == value.last, quote == "\"" || quote == "'" {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        return values
    }

    var profile: RelayConfig.Profile {
        .init(ready: (endpoint == LingxSession.origin || endpoint.scheme == "wss") && endpoint.host != nil && !apiKey.isEmpty,
              model: model, speaker: speaker, instructions: instructions,
              endpointHost: endpoint.host ?? "")
    }

    func request(for provider: Provider) -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        switch provider {
        case .doubao: request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        case .lingx: break
        case .qwen: request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    static var config: RelayConfig {
        RelayConfig(providers: profiles.mapValues(\.profile),
                    asrFormat: "pcm", ttsFormat: "pcm_s16le",
                    inputRate: 16_000, outputRate: 24_000, searchEnabled: false)
    }
}
