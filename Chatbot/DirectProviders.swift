import Foundation

struct DirectProvider: Decodable {
    let endpoint: URL
    let apiKey: String
    let model: String
    let speaker: String
    let instructions: String

    static let profiles: [String: Self] = {
        guard let url = Bundle.main.url(forResource: "LocalProviders", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Self].self, from: data)) ?? [:]
    }()

    var profile: RelayConfig.Profile {
        .init(ready: endpoint.scheme == "wss" && endpoint.host != nil && !apiKey.isEmpty,
              model: model, speaker: speaker, instructions: instructions,
              endpointHost: endpoint.host ?? "")
    }

    func request(for provider: Provider) -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        switch provider {
        case .doubao: request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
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
