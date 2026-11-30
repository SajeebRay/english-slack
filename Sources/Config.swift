import Foundation

/// Settings saved in ~/Library/Application Support/EnglishSlack/config.json (readable only by you).
struct AppConfig: Codable, Equatable {
    var slackToken: String = ""
    var claudeKey: String = ""
    var model: String = "claude-opus-5-5"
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
