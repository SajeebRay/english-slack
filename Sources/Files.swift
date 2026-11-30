import AppKit
import Foundation

/// Downloads Slack's private files with your token and caches them on disk.
actor FileStore {
    private let token: String
    private var memory: [String: Data] = [:]
    private let root: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("EnglishSlack", isDirectory: true)
    }()

    init(token: String) { self.token = token }

    /// Same name for the same URL across launches (Swift's hashValue changes every run).
    private static func stableName(_ s: String) -> String {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return String(h, radix: 36)
    }

    private func fetch(_ urlString: String) async throws -> Data {
        guard let url = URL(string: urlString) else { throw SlackError(message: "Bad file address.") }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 300
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = resp as? HTTPURLResponse
        let type = http?.value(forHTTPHeaderField: "Content-Type") ?? ""
        guard http?.statusCode == 200, !type.hasPrefix("text/html") else {
            throw SlackError(message: "Couldn't download the file. Your Slack app may need the files:read permission.")
        }
        return data
    }

    /// Small preview images (kept in memory and on disk).
    func thumbnail(_ urlString: String) async throws -> Data {
        if let d = memory[urlString] { return d }
        let file = root.appendingPathComponent("thumbs", isDirectory: true)
            .appendingPathComponent(Self.stableName(urlString))
        if let d = try? Data(contentsOf: file) {
            memory[urlString] = d
            return d
        }
        let d = try await fetch(urlString)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: file)
        memory[urlString] = d
        return d
    }

    /// Full file, saved under ~/Library/Caches/EnglishSlack/files/<id>/<name>.
    func download(_ f: SlackFile) async throws -> URL {
        let dir = root.appendingPathComponent("files", isDirectory: true).appendingPathComponent(f.id, isDirectory: true)
        let safeName = f.name.replacingOccurrences(of: "/", with: "-")
        let dest = dir.appendingPathComponent(safeName.isEmpty ? "file" : safeName)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        guard let src = f.urlPrivate else {
            throw SlackError(message: "This file can't be downloaded (it may have been deleted).")
        }
        let data = try await fetch(src)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: dest, options: .atomic)
        return dest
    }
}

extension AppModel {
    private func local(_ f: SlackFile) async -> URL? {
        guard let fileStore else { return nil }
        status = "Downloading \(f.name)…"
        defer { status = "" }
        do {
            let url = try await fileStore.download(f)
            error = nil
            return url
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    /// Quick Look preview inside the app (PDFs, images, Office docs, …).
    func preview(_ f: SlackFile) async {
        if let url = await local(f) { previewURL = url }
    }

    func openExternally(_ f: SlackFile) async {
        if let url = await local(f) { NSWorkspace.shared.open(url) }
    }

    func saveToDownloads(_ f: SlackFile) async {
        guard let url = await local(f) else { return }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var dest = downloads.appendingPathComponent(url.lastPathComponent)
        var n = 1
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        while FileManager.default.fileExists(atPath: dest.path) {
            n += 1
            dest = downloads.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
        }
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            self.error = "Couldn't save to Downloads: \(error.localizedDescription)"
        }
    }

    func openInSlack(_ f: SlackFile) {
        if let link = f.permalink, let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
}
