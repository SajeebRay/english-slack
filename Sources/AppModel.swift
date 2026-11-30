import AppKit
import Foundation

@MainActor
final class AppModel: ObservableObject {
    @Published var config = ConfigStore.load()
    @Published var conversations: [SlackConversation] = []
    @Published private(set) var selected: String?
    @Published var messages: [SlackMessage] = []
    @Published var translations: [String: String] = [:]   // cacheKey -> English
    @Published var status = ""
    @Published var error: String?
    @Published var teamName = ""
    @Published var loading = false

    @Published var unread: [String: Int] = [:]             // conversation -> unread count
    @Published var previewURL: URL?                         // file shown in Quick Look
    var fileStore: FileStore?

    private(set) var userNames: [String: String] = [:]
    private(set) var myUserID = ""
    private var teamID = ""
    var slack: SlackAPI?
    var translator: Translator?
    private var pollTask: Task<Void, Never>?
    // Activity tracking (see Activity.swift)
    var activityTask: Task<Void, Never>?
    var lastRead: [String: String] = [:]      // conversation -> Slack last_read ts
    var notifiedUpTo: [String: Double] = [:]  // conversation -> newest ts already notified
    var startedAt = Date().timeIntervalSince1970
    var markReadWarned = false

    var isConfigured: Bool { !config.slackToken.isEmpty && !config.activeKey.isEmpty }

    func save(_ newConfig: AppConfig) {
        config = newConfig
        ConfigStore.save(newConfig)
        Task { await start() }
    }

    func start() async {
        pollTask?.cancel()
        guard isConfigured else { return }
        let api = SlackAPI(token: config.slackToken)
        slack = api
        translator = Translator(provider: config.provider, key: config.activeKey, model: config.activeModel)
        fileStore = FileStore(token: config.slackToken)
        loading = true
        defer { loading = false }
        do {
            let auth = try await api.authTest()
            teamID = auth.teamID
            teamName = auth.teamName
            myUserID = auth.userID
            userNames = try await api.userNames()
            conversations = try await api.conversations(names: userNames)
            error = nil
        } catch {
            self.error = error.localizedDescription
            return
        }
        if selected == nil || !conversations.contains(where: { $0.id == selected }) {
            selected = conversations.first(where: { $0.name == "general" })?.id ?? conversations.first?.id
        }
        startPolling()
        startActivityTracking()
    }

    func select(_ id: String?) {
        guard id != selected else { return }
        selected = id
        messages = []
        startPolling()
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    func refresh() async {
        guard let slack, let channel = selected else { return }
        do {
            let msgs = try await slack.history(channel: channel)
            guard channel == selected else { return }
            if msgs != messages { messages = msgs }
            await markSelectedRead()
            await translateMissing(msgs, channel: channel)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func thread(for message: SlackMessage) async -> [SlackMessage] {
        guard let slack, let channel = selected else { return [] }
        do {
            let msgs = try await slack.replies(channel: channel, ts: message.threadTs ?? message.id)
            await translateMissing(msgs, channel: channel)
            return msgs
        } catch {
            self.error = error.localizedDescription
            return []
        }
    }

    private func translateMissing(_ msgs: [SlackMessage], channel: String) async {
        guard let translator else { return }
        var todo: [(key: String, text: String)] = []
        for m in msgs where Japanese.contains(m.text) {
            let k = Translator.cacheKey(channel: channel, ts: m.id, text: m.text)
            if translations[k] != nil { continue }
            if let t = await translator.cached(k) {
                translations[k] = t
            } else {
                todo.append((k, readable(m.text)))
            }
        }
        guard !todo.isEmpty else { return }
        status = "Translating \(todo.count) message\(todo.count == 1 ? "" : "s")…"
        do {
            let result = try await translator.translate(todo)
            translations.merge(result) { $1 }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        status = ""
    }

    // MARK: - Sending & reactions

    /// Posts `text` as you in the selected conversation (or a thread). Returns true on success.
    func send(_ text: String, threadTs: String? = nil) async -> Bool {
        guard let slack, let channel = selected else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            try await slack.send(channel: channel, text: trimmed, threadTs: threadTs)
            error = nil
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func japanese(for text: String) async -> String? {
        guard let translator else { return nil }
        status = "Translating to Japanese…"
        defer { status = "" }
        do {
            let ja = try await translator.toJapanese(text)
            error = nil
            return ja
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func iReacted(_ r: SlackReaction) -> Bool { r.users.contains(myUserID) }

    /// Adds the reaction if you haven't, removes it if you have. Returns the updated message.
    func toggleReaction(_ name: String, on m: SlackMessage) async -> SlackMessage {
        guard let slack, let channel = selected else { return m }
        let has = m.reactions.first { $0.name == name }.map(iReacted) ?? false
        do {
            try await slack.setReaction(name, on: m.id, channel: channel, add: !has)
            error = nil
        } catch {
            self.error = error.localizedDescription
            return m
        }
        // Update locally right away so the UI reacts instantly.
        var updated = m
        var list = m.reactions
        if let i = list.firstIndex(where: { $0.name == name }) {
            let r = list[i]
            let users = has ? r.users.filter { $0 != myUserID } : r.users + [myUserID]
            if users.isEmpty { list.remove(at: i) } else { list[i] = SlackReaction(name: name, count: users.count, users: users) }
        } else if !has {
            list.append(SlackReaction(name: name, count: 1, users: [myUserID]))
        }
        updated.reactions = list
        if let i = messages.firstIndex(where: { $0.id == m.id }) { messages[i] = updated }
        return updated
    }

    // MARK: - Display helpers

    func english(for m: SlackMessage) -> String? {
        guard let channel = selected, Japanese.contains(m.text) else { return nil }
        return translations[Translator.cacheKey(channel: channel, ts: m.id, text: m.text)]
    }

    func needsTranslation(_ m: SlackMessage) -> Bool { Japanese.contains(m.text) }

    func author(_ m: SlackMessage) -> String {
        if let u = m.user { return userNames[u] ?? u }
        return m.botName ?? "Bot"
    }

    /// Turns Slack markup (<@U123>, <#C1|name>, <url|label>, &amp;) into plain readable text.
    func readable(_ text: String) -> String {
        var out = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">") {
            out += rest[..<open]
            let inner = rest[rest.index(after: open)..<close]
            let parts = inner.split(separator: "|", maxSplits: 1).map(String.init)
            let target = parts.first ?? ""
            let label = parts.count > 1 ? parts[1] : nil
            if target.hasPrefix("@") {
                out += "@" + (userNames[String(target.dropFirst())] ?? label ?? String(target.dropFirst()))
            } else if target.hasPrefix("#") {
                out += "#" + (label ?? String(target.dropFirst()))
            } else if target.hasPrefix("!") {
                out += "@" + (label ?? String(target.dropFirst()).components(separatedBy: "^").first ?? "")
            } else {
                out += label ?? target
            }
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        return out
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    var selectedConversation: SlackConversation? {
        conversations.first { $0.id == selected }
    }

    func openInSlack() {
        guard let channel = selected,
              let url = URL(string: "slack://channel?team=\(teamID)&id=\(channel)") else { return }
        NSWorkspace.shared.open(url)
    }
}
