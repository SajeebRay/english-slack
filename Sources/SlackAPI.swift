import Foundation

struct SlackError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct SlackConversation: Identifiable, Hashable {
    enum Kind: Int { case channel, privateChannel, group, dm }
    let id: String
    let name: String
    let kind: Kind
}

struct SlackMessage: Identifiable, Hashable {
    let id: String          // Slack "ts"
    let user: String?
    let botName: String?
    let text: String
    let threadTs: String?
    let replyCount: Int
    let files: [SlackFile]
    var reactions: [SlackReaction] = []
    var date: Date { Date(timeIntervalSince1970: Double(id) ?? 0) }
}

struct SlackFile: Hashable {
    let id: String
    let name: String
    let mimetype: String
    let permalink: String?
    let urlPrivate: String?   // full file (needs your token to download)
    let thumb: String?        // preview image for photos and PDFs
    var isImage: Bool { mimetype.hasPrefix("image/") }
}

struct SlackReaction: Hashable {
    let name: String
    let count: Int
    let users: [String]
}

/// Read-only Slack Web API client using your personal (user) token.
final class SlackAPI: @unchecked Sendable {
    let token: String
    init(token: String) { self.token = token }

    /// Reads use GET with query params; writes (post: true) send a form body so
    /// message text never goes in a URL.
    func call(_ method: String, _ params: [String: String] = [:], post: Bool = false) async throws -> [String: Any] {
        var req: URLRequest
        if post {
            req = URLRequest(url: URL(string: "https://slack.com/api/\(method)")!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            req.httpBody = params.map { k, v in
                "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
            }.joined(separator: "&").data(using: .utf8)
        } else {
            var comps = URLComponents(string: "https://slack.com/api/\(method)")!
            comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
            req = URLRequest(url: comps.url!)
        }
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode == 429 {
            let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "5") ?? 5
            try await Task.sleep(for: .seconds(wait))
            return try await call(method, params, post: post)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SlackError(message: "Unexpected response from Slack.")
        }
        guard json["ok"] as? Bool == true else {
            let err = json["error"] as? String ?? "unknown_error"
            var hint = ""
            if err == "invalid_auth" || err == "not_authed" {
                hint = " Check the Slack token in Settings (it should start with xoxp-)."
            } else if err == "missing_scope" {
                let needed = json["needed"] as? String ?? ""
                hint = " Your Slack app needs the \(needed) permission: add it under OAuth & Permissions → User Token Scopes, then reinstall."
            }
            throw SlackError(message: "Slack error in \(method): \(err).\(hint)")
        }
        return json
    }

    private func paged(_ method: String, _ params: [String: String], key: String) async throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        var cursor = ""
        repeat {
            var p = params
            if !cursor.isEmpty { p["cursor"] = cursor }
            let json = try await call(method, p)
            out += (json[key] as? [[String: Any]]) ?? []
            cursor = ((json["response_metadata"] as? [String: Any])?["next_cursor"] as? String) ?? ""
        } while !cursor.isEmpty
        return out
    }

    func authTest() async throws -> (teamID: String, teamName: String, userID: String) {
        let j = try await call("auth.test")
        return (j["team_id"] as? String ?? "", j["team"] as? String ?? "", j["user_id"] as? String ?? "")
    }

    /// user ID -> display name
    func userNames() async throws -> [String: String] {
        let members = try await paged("users.list", ["limit": "200"], key: "members")
        var names: [String: String] = [:]
        for m in members {
            guard let id = m["id"] as? String else { continue }
            let profile = m["profile"] as? [String: Any] ?? [:]
            let display = (profile["display_name"] as? String) ?? ""
            let real = (profile["real_name"] as? String) ?? (m["real_name"] as? String) ?? ""
            names[id] = !display.isEmpty ? display : (!real.isEmpty ? real : (m["name"] as? String ?? id))
        }
        return names
    }

    func conversations(names: [String: String]) async throws -> [SlackConversation] {
        let raw = try await paged("conversations.list", [
            "types": "public_channel,private_channel,mpim,im",
            "exclude_archived": "true",
            "limit": "200",
        ], key: "channels")
        var out: [SlackConversation] = []
        for c in raw {
            guard let id = c["id"] as? String else { continue }
            if c["is_im"] as? Bool == true {
                if c["is_user_deleted"] as? Bool == true { continue }
                let uid = c["user"] as? String ?? ""
                if uid == "USLACKBOT" { continue }
                out.append(.init(id: id, name: names[uid] ?? uid, kind: .dm))
            } else if c["is_mpim"] as? Bool == true {
                // "mpdm-alice--bob--carol-1" -> "alice, bob, carol"
                var n = (c["name"] as? String ?? "group")
                if n.hasPrefix("mpdm-") { n.removeFirst(5) }
                if let dash = n.lastIndex(of: "-") { n = String(n[..<dash]) }
                out.append(.init(id: id, name: n.replacingOccurrences(of: "--", with: ", "), kind: .group))
            } else if c["is_member"] as? Bool == true {
                let priv = c["is_private"] as? Bool == true
                out.append(.init(id: id, name: c["name"] as? String ?? id, kind: priv ? .privateChannel : .channel))
            }
        }
        return out.sorted {
            ($0.kind == .dm || $0.kind == .group ? 1 : 0, $0.name.lowercased())
                < ($1.kind == .dm || $1.kind == .group ? 1 : 0, $1.name.lowercased())
        }
    }

    func history(channel: String, limit: Int = 50, oldest: String? = nil) async throws -> [SlackMessage] {
        var p = ["channel": channel, "limit": String(limit)]
        if let oldest { p["oldest"] = oldest }
        let j = try await call("conversations.history", p)
        return parse(j["messages"]).reversed()   // oldest first
    }

    func replies(channel: String, ts: String) async throws -> [SlackMessage] {
        let j = try await call("conversations.replies", ["channel": channel, "ts": ts, "limit": "200"])
        return parse(j["messages"])
    }

    /// The timestamp up to which you've read this conversation in Slack.
    func lastRead(channel: String) async throws -> String? {
        let j = try await call("conversations.info", ["channel": channel])
        return (j["channel"] as? [String: Any])?["last_read"] as? String
    }

    /// Marks the conversation as read in Slack up to `ts` (clears Slack's unread badge).
    func markRead(channel: String, ts: String) async throws {
        _ = try await call("conversations.mark", ["channel": channel, "ts": ts], post: true)
    }

    /// Uploads files to a conversation (optionally in a thread, with a message).
    func upload(files: [URL], channel: String, threadTs: String?, comment: String?) async throws {
        var ids: [[String: String]] = []
        for url in files {
            let data = try Data(contentsOf: url)
            let name = url.lastPathComponent
            let j = try await call("files.getUploadURLExternal",
                                   ["filename": name, "length": String(data.count)], post: true)
            guard let uploadURL = (j["upload_url"] as? String).flatMap(URL.init(string:)),
                  let fileID = j["file_id"] as? String
            else { throw SlackError(message: "Slack didn't return an upload address for \(name).") }
            var req = URLRequest(url: uploadURL)
            req.httpMethod = "POST"
            req.timeoutInterval = 600
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let (_, resp) = try await URLSession.shared.upload(for: req, from: data)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                throw SlackError(message: "Uploading \(name) failed.")
            }
            ids.append(["id": fileID, "title": name])
        }
        var p = ["files": String(data: try JSONSerialization.data(withJSONObject: ids), encoding: .utf8)!,
                 "channel_id": channel]
        if let threadTs { p["thread_ts"] = threadTs }
        if let comment, !comment.isEmpty { p["initial_comment"] = comment }
        _ = try await call("files.completeUploadExternal", p, post: true)
    }

    /// Posts as you. threadTs = reply in that thread.
    func send(channel: String, text: String, threadTs: String?) async throws {
        var p = ["channel": channel, "text": text]
        if let threadTs { p["thread_ts"] = threadTs }
        _ = try await call("chat.postMessage", p, post: true)
    }

    func setReaction(_ name: String, on ts: String, channel: String, add: Bool) async throws {
        do {
            _ = try await call(add ? "reactions.add" : "reactions.remove",
                               ["channel": channel, "timestamp": ts, "name": name], post: true)
        } catch let e as SlackError where e.message.contains("already_reacted") || e.message.contains("no_reaction") {
            // already in the desired state
        }
    }

    private func parse(_ any: Any?) -> [SlackMessage] {
        let list = any as? [[String: Any]] ?? []
        let hidden: Set<String> = ["channel_join", "channel_leave", "group_join", "group_leave"]
        return list.compactMap { m in
            if let st = m["subtype"] as? String, hidden.contains(st) { return nil }
            guard let ts = m["ts"] as? String else { return nil }
            let files = (m["files"] as? [[String: Any]] ?? []).compactMap { f -> SlackFile? in
                guard let name = (f["name"] as? String) ?? (f["title"] as? String) else { return nil }
                let thumbKeys = ["thumb_720", "thumb_480", "thumb_360", "thumb_pdf"]
                return SlackFile(
                    id: f["id"] as? String ?? name,
                    name: name,
                    mimetype: f["mimetype"] as? String ?? "",
                    permalink: f["permalink"] as? String,
                    urlPrivate: (f["url_private_download"] as? String) ?? (f["url_private"] as? String),
                    thumb: thumbKeys.lazy.compactMap { f[$0] as? String }.first
                )
            }
            let text = m["text"] as? String ?? ""
            if text.isEmpty && files.isEmpty { return nil }
            return SlackMessage(
                id: ts,
                user: m["user"] as? String,
                botName: (m["bot_profile"] as? [String: Any])?["name"] as? String ?? m["username"] as? String,
                text: text,
                threadTs: m["thread_ts"] as? String,
                replyCount: m["reply_count"] as? Int ?? 0,
                files: files,
                reactions: (m["reactions"] as? [[String: Any]] ?? []).compactMap { r in
                    guard let name = r["name"] as? String else { return nil }
                    return SlackReaction(name: name, count: r["count"] as? Int ?? 0,
                                         users: r["users"] as? [String] ?? [])
                }
            )
        }
    }
}
