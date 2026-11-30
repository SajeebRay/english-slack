import Foundation

/// Settings saved in ~/Library/Application Support/EnglishSlack/config.json (readable only by you).
/// Which service translates messages.
enum TranslationProvider: String, Codable, CaseIterable, Identifiable {
    case gemini, claude
    var id: String { rawValue }
    var label: String {
        switch self {
        case .gemini: "Google Gemini (free tier)"
        case .claude: "Anthropic Claude (paid)"
        }
    }
}

struct AppConfig: Codable, Equatable {
    var slackToken: String = ""
    var provider: TranslationProvider = .gemini
    var claudeKey: String = ""
    var model: String = "claude-opus-5-5"
    var geminiKey: String = ""
    var geminiModel: String = "gemini-3.5-flash-lite"

    var activeKey: String { provider == .gemini ? geminiKey : claudeKey }
    var activeModel: String { provider == .gemini ? geminiModel : model }

    init() {}

    // Reads older config files that don't have the newer fields.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slackToken = try c.decodeIfPresent(String.self, forKey: .slackToken) ?? ""
        claudeKey = try c.decodeIfPresent(String.self, forKey: .claudeKey) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? model
        geminiKey = try c.decodeIfPresent(String.self, forKey: .geminiKey) ?? ""
        geminiModel = try c.decodeIfPresent(String.self, forKey: .geminiModel) ?? geminiModel
        // Existing setups keep using Claude until a Gemini key is added.
        provider = try c.decodeIfPresent(TranslationProvider.self, forKey: .provider)
            ?? (claudeKey.isEmpty ? .gemini : .claude)
    }
}

enum ConfigStore {
    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("EnglishSlack", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static var configURL: URL { dir.appendingPathComponent("config.json") }
    static var cacheURL: URL { dir.appendingPathComponent("translations.json") }

    static func load() -> AppConfig {
        guard let data = try? Data(contentsOf: configURL),
              let config = try? JSONDecoder().decode(AppConfig.self, from: data)
        else { return AppConfig() }
        return config
    }

    static func save(_ config: AppConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        try? data.write(to: configURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }
}
