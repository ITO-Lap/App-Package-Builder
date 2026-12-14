import Foundation

struct LLMResponse: Equatable {
    let text: String
    let model: String
}

enum LLMError: LocalizedError, Equatable {
    case missingAPIKey
    case http(status: Int, message: String)
    case invalidResponse
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "No API key is saved. Add one under AI Settings."
        case .http(let status, let message):
            return "The AI service returned HTTP \(status): \(message)"
        case .invalidResponse:
            return "The AI service returned a response this app could not read."
        case .emptyResponse:
            return "The AI service returned no text."
        }
    }
}

protocol LLMClient {
    func complete(system: String, user: String, maxTokens: Int) async throws -> LLMResponse
}

/// Settings for the AI layer. The API key is never stored here; see `AIKeyStore`.
struct AIConfiguration: Equatable {
    static let defaultModel = "claude-sonnet-5-5"

    var isEnabled: Bool
    var model: String

    private enum Keys {
        static let enabled = "ai.enabled"
        static let model = "ai.model"
    }

    static func load(from defaults: UserDefaults = .standard) -> AIConfiguration {
        let model = defaults.string(forKey: Keys.model)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return AIConfiguration(
            isEnabled: defaults.bool(forKey: Keys.enabled),
            model: model.isEmpty ? defaultModel : model
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(isEnabled, forKey: Keys.enabled)
        defaults.set(model, forKey: Keys.model)
    }
}

/// Keychain storage for the single AI API key.
struct AIKeyStore {
    static let account = "anthropic-api-key"
    private let keychain: KeychainStoring

    init(keychain: KeychainStoring = KeychainStore(service: "com.apppackagebuilder.ai")) {
        self.keychain = keychain
    }

    func load() -> String? {
        let value = try? keychain.getSecret(account: Self.account)
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    func save(_ key: String) throws {
        try keychain.setSecret(key.trimmingCharacters(in: .whitespacesAndNewlines), account: Self.account)
    }

    func delete() throws {
        try keychain.deleteSecret(account: Self.account)
    }
}

/// Anthropic Messages API client. Sends only the system and user strings it is
/// given: callers are responsible for redaction before calling it.
struct AnthropicClient: LLMClient {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2023-06-01"

    let apiKey: String
    let model: String
    let session: URLSession
    let endpoint: URL

    init(apiKey: String, model: String = AIConfiguration.defaultModel, session: URLSession = .shared, endpoint: URL = AnthropicClient.endpoint) {
        self.apiKey = apiKey
        self.model = model
        self.session = session
        self.endpoint = endpoint
    }

    func makeRequest(system: String, user: String, maxTokens: Int) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw LLMError.missingAPIKey }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": [["role": "user", "content": user]]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func complete(system: String, user: String, maxTokens: Int) async throws -> LLMResponse {
        let request = try makeRequest(system: system, user: user, maxTokens: maxTokens)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LLMError.invalidResponse }
        return try Self.parse(data: data, status: http.statusCode, fallbackModel: model)
    }

    static func parse(data: Data, status: Int, fallbackModel: String) throws -> LLMResponse {
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard (200..<300).contains(status) else {
            let errorObject = object?["error"] as? [String: Any]
            let message = (errorObject?["message"] as? String) ?? "Request failed."
            throw LLMError.http(status: status, message: message)
        }
        guard let object, let content = object["content"] as? [[String: Any]] else {
            throw LLMError.invalidResponse
        }
        let text = content
            .filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }
            .joined(separator: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LLMError.emptyResponse }
        return LLMResponse(text: text, model: (object["model"] as? String) ?? fallbackModel)
    }
}
