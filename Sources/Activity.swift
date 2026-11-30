import AppKit
import Foundation
import UserNotifications

/// Which new messages pop up a desktop notification.
enum NotifyMode: String, CaseIterable, Identifiable {
    case mentions, all, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .mentions: "Direct messages and mentions"
        case .all: "All new messages"
        case .off: "Off"
        }
    }
    static var current: NotifyMode {
        NotifyMode(rawValue: UserDefaults.standard.string(forKey: "notifyMode") ?? "") ?? .mentions
    }
}

/// Posts macOS notifications and opens the right conversation when one is clicked.
final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = Notifier()
    var onOpen: (@MainActor (String) -> Void)?

    func setup() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func post(title: String, body: String, channel: String, id: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = channel
        content.userInfo = ["channel": channel]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let channel = response.notification.request.content.userInfo["channel"] as? String
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
            if let channel, !channel.isEmpty { self.onOpen?(channel) }
        }
        completionHandler()
    }
}

extension AppModel {
    /// Checks every conversation for new messages: updates unread counts, the Dock badge,
    /// and posts notifications. Runs while the app is open, even with the window closed.
    func startActivityTracking() {
        activityTask?.cancel()
        Notifier.shared.onOpen = { [weak self] channel in self?.select(channel) }
        activityTask = Task { [weak self] in
            var cycle = 0
            while !Task.isCancelled {
                guard let self else { return }
                await self.checkActivity(refreshLastRead: cycle % 10 == 0)
                cycle += 1
                let wait = max(30.0, Double(self.conversations.count) * 1.5)
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private func checkActivity(refreshLastRead: Bool) async {
        guard let slack else { return }
        let mode = NotifyMode.current
        for conv in conversations {
            if Task.isCancelled { return }
            do {
                if refreshLastRead || lastRead[conv.id] == nil {
                    // Picks up reads you did in the normal Slack app too.
                    lastRead[conv.id] = try await slack.lastRead(channel: conv.id) ?? "0"
                }
                let floor = lastRead[conv.id] ?? "0"
                let msgs = try await slack.history(channel: conv.id, limit: 30, oldest: floor)
                    .filter { $0.user != nil && $0.user != myUserID && (Double($0.id) ?? 0) > (Double(floor) ?? 0) }
                let viewingNow = conv.id == selected && NSApp.isActive
                unread[conv.id] = viewingNow ? 0 : msgs.count

                // Notify only about messages that arrived after the app started.
                let already = notifiedUpTo[conv.id] ?? startedAt
                let fresh = msgs.filter { (Double($0.id) ?? 0) > already }
                if let newest = fresh.compactMap({ Double($0.id) }).max() { notifiedUpTo[conv.id] = newest }
                guard !viewingNow, mode != .off else { continue }
                for m in fresh.suffix(3) where shouldNotify(m, in: conv, mode: mode) {
                    await notify(m, in: conv)
                }
            } catch {
                continue   // one failing conversation shouldn't stop the rest
            }
        }
        updateDockBadge()
    }

    private func shouldNotify(_ m: SlackMessage, in conv: SlackConversation, mode: NotifyMode) -> Bool {
        if mode == .all || conv.kind == .dm || conv.kind == .group { return true }
        return m.text.contains("<@\(myUserID)>") || m.text.contains("<!channel>")
            || m.text.contains("<!here>") || m.text.contains("<!everyone>")
    }

    private func notify(_ m: SlackMessage, in conv: SlackConversation) async {
        var body = readable(m.text)
        if Japanese.contains(m.text), let translator {
            let key = Translator.cacheKey(channel: conv.id, ts: m.id, text: m.text)
            if let cached = await translator.cached(key) {
                body = cached
            } else if let r = try? await translator.translate([(key, body)]), let e = r[key] {
                body = e
                translations[key] = e
            }
        }
        if body.isEmpty, !m.files.isEmpty { body = "📎 " + m.files.map(\.name).joined(separator: ", ") }
        let place = conv.kind == .dm ? "" : (conv.kind == .group ? " (group)" : " in #\(conv.name)")
        Notifier.shared.post(title: author(m) + place, body: body, channel: conv.id, id: "\(conv.id):\(m.id)")
    }

    /// Marks the open conversation as read in Slack (only while you're looking at it).
    func markSelectedRead() async {
        guard let slack, let channel = selected, NSApp.isActive,
              let latest = messages.last(where: { $0.user != myUserID })?.id ?? messages.last?.id
        else { return }
        unread[channel] = 0
        updateDockBadge()
        if let lr = lastRead[channel], (Double(lr) ?? 0) >= (Double(latest) ?? 0) { return }
        do {
            try await slack.markRead(channel: channel, ts: latest)
            lastRead[channel] = latest
        } catch {
            lastRead[channel] = latest   // don't retry every refresh
            if !markReadWarned {
                markReadWarned = true
                self.error = error.localizedDescription
            }
        }
    }

    func updateDockBadge() {
        let total = unread.values.reduce(0, +)
        NSApp.dockTile.badgeLabel = total > 0 ? String(total) : nil
    }

    // MARK: - Files

    func sendFiles(_ urls: [URL], comment: String, threadTs: String?) async -> Bool {
        guard let slack, let channel = selected, !urls.isEmpty else { return false }
        status = "Uploading \(urls.count) file\(urls.count == 1 ? "" : "s")…"
        defer { status = "" }
        do {
            try await slack.upload(files: urls, channel: channel, threadTs: threadTs,
                                   comment: comment.trimmingCharacters(in: .whitespacesAndNewlines))
            error = nil
            try? await Task.sleep(for: .seconds(1))   // Slack posts the file message asynchronously
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}
