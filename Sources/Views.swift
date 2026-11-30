import SwiftUI
import UniformTypeIdentifiers
import QuickLook

/// Simple view-owned state holder (used instead of @State, whose macro plugin
/// isn't shipped with the Command Line Tools).
final class Box<T>: ObservableObject {
    @Published var value: T
    init(_ value: T) { self.value = value }
}

@main
struct EnglishSlackApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("English Slack") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 820, minHeight: 520)
                .task {
                    Notifier.shared.setup()
                    await model.start()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await model.refresh() }
                }
        }
        .defaultSize(width: 1000, height: 700)

        Settings {
            SettingsView().environmentObject(model).frame(width: 540)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.isConfigured {
            NavigationSplitView {
                Sidebar()
            } detail: {
                MessagesView()
            }
            .quickLookPreview($model.previewURL)
        } else {
            SetupView()
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let selection = Binding<String?>(get: { model.selected }, set: { model.select($0) })
        List(selection: selection) {
            section("Channels", kinds: [.channel, .privateChannel])
            section("Direct messages", kinds: [.dm, .group])
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        .overlay {
            if model.loading && model.conversations.isEmpty { ProgressView("Loading Slack…") }
        }
        .safeAreaInset(edge: .bottom) {
            if !model.teamName.isEmpty {
                Text(model.teamName).font(.caption).foregroundStyle(.secondary).padding(8)
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, kinds: Set<SlackConversation.Kind>) -> some View {
        let items = model.conversations.filter { kinds.contains($0.kind) }
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { c in
                    let count = model.unread[c.id] ?? 0
                    Label(c.name, systemImage: icon(c.kind))
                        .fontWeight(count > 0 ? .bold : .regular)
                        .badge(count)
                        .tag(Optional(c.id))
                }
            }
        }
    }

    private func icon(_ k: SlackConversation.Kind) -> String {
        switch k {
        case .channel: "number"
        case .privateChannel: "lock"
        case .group: "person.2"
        case .dm: "person"
        }
    }
}

// MARK: - Messages

struct MessagesView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("showOriginal") private var showOriginal = true
    @StateObject private var openThread = Box<SlackMessage?>(nil)

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(model.messages) { m in
                            MessageRow(message: m, showOriginal: showOriginal,
                                       onThread: { openThread.value = m })
                                .id(m.id)
                        }
                    }
                    .padding(.vertical, 12)
                }
                .onChange(of: model.messages.last?.id) { _, last in
                    if let last { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            .overlay {
                if model.messages.isEmpty && model.selectedConversation != nil { ProgressView() }
            }
            StatusBar()
            Divider()
            Composer(placeholder: "Message \(title)", threadTs: nil)
                .id(model.selectedConversation?.id)   // fresh draft per conversation
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $showOriginal) { Label("Show Japanese", systemImage: "character.bubble") }
                    .help("Show the original Japanese under each translation")
                Button { Task { await model.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                Button { model.openInSlack() } label: { Label("Open in Slack", systemImage: "arrow.up.forward.app") }
                    .help("Open this conversation in the Slack app")
            }
        }
        .sheet(item: $openThread.value) { m in
            ThreadView(parent: m).environmentObject(model)
        }
    }

    private var title: String {
        guard let c = model.selectedConversation else { return "English Slack" }
        return c.kind == .channel || c.kind == .privateChannel ? "#\(c.name)" : c.name
    }
}

struct MessageRow: View {
    @EnvironmentObject var model: AppModel
    let message: SlackMessage
    let showOriginal: Bool
    var onThread: (() -> Void)?
    var onUpdate: ((SlackMessage) -> Void)?
    @StateObject private var hovering = Box(false)
    @StateObject private var picker = Box(false)

    var body: some View {
        let original = model.readable(message.text)
        let english = model.english(for: message)
        let pending = model.needsTranslation(message) && english == nil

        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.author(message)).font(.headline)
                Text(message.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
                if english != nil {
                    Text("translated").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.blue.opacity(0.15), in: Capsule()).foregroundStyle(.blue)
                }
                Spacer()
                actions.opacity(hovering.value || picker.value ? 1 : 0)
            }
            Text(english ?? original).textSelection(.enabled)
                .foregroundStyle(pending ? .secondary : .primary)
            if pending {
                Text("Translating…").font(.caption).foregroundStyle(.secondary)
            } else if english != nil && showOriginal {
                Text(original).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2) }
            }
            ForEach(message.files, id: \.self) { f in FileView(file: f) }
            if !message.reactions.isEmpty {
                HStack(spacing: 4) {
                    ForEach(message.reactions, id: \.name) { r in
                        let mine = model.iReacted(r)
                        Button { react(r.name) } label: {
                            Text("\(Emoji.display(r.name)) \(r.count)").font(.callout)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(mine ? Color.blue.opacity(0.18) : Color.secondary.opacity(0.12), in: Capsule())
                                .overlay(Capsule().stroke(mine ? Color.blue.opacity(0.6) : .clear))
                        }
                        .buttonStyle(.plain)
                        .help(mine ? "Remove your :\(r.name): reaction" : "React with :\(r.name):")
                    }
                }
            }
            if message.replyCount > 0, let onThread {
                Button("\(message.replyCount) repl\(message.replyCount == 1 ? "y" : "ies")", action: onThread)
                    .buttonStyle(.link).font(.callout)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovering.value ? Color.secondary.opacity(0.06) : .clear)
        .onHover { hovering.value = $0 }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            Button { picker.value = true } label: { Image(systemName: "face.smiling") }
                .help("Add reaction")
                .popover(isPresented: $picker.value, arrowEdge: .bottom) {
                    EmojiPicker { name in
                        picker.value = false
                        react(name)
                    }
                }
            if let onThread {
                Button(action: onThread) { Image(systemName: "arrowshape.turn.up.left") }
                    .help("Reply in thread")
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(.background, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
    }

    private func react(_ name: String) {
        Task {
            let updated = await model.toggleReaction(name, on: message)
            onUpdate?(updated)
        }
    }
}

/// A file in a message: photos and PDFs show a preview image; click to open in Quick Look.
struct FileView: View {
    @EnvironmentObject var model: AppModel
    let file: SlackFile
    @StateObject private var image = Box<NSImage?>(nil)
    @StateObject private var failed = Box(false)

    var body: some View {
        Button { Task { await model.preview(file) } } label: { content }
            .buttonStyle(.plain)
            .help("Click to preview · right-click for more")
            .contextMenu {
                Button("Preview") { Task { await model.preview(file) } }
                Button("Open with default app") { Task { await model.openExternally(file) } }
                Button("Save to Downloads") { Task { await model.saveToDownloads(file) } }
                if file.permalink != nil { Button("Open in Slack") { model.openInSlack(file) } }
            }
            .task(id: file.thumb) {
                guard let thumb = file.thumb, image.value == nil, let store = model.fileStore else { return }
                if let data = try? await store.thumbnail(thumb), let img = NSImage(data: data) {
                    image.value = img
                } else {
                    failed.value = true
                }
            }
    }

    @ViewBuilder private var content: some View {
        if let img = image.value {
            VStack(alignment: .leading, spacing: 3) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 360, maxHeight: 260, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                Label(file.name, systemImage: icon).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        } else if file.thumb != nil && !failed.value {
            RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1))
                .frame(width: 240, height: 160)
                .overlay(ProgressView().controlSize(.small))
        } else {
            Label(file.name, systemImage: icon).font(.callout)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var icon: String {
        if file.isImage { return "photo" }
        if file.mimetype == "application/pdf" { return "doc.richtext" }
        if file.mimetype.hasPrefix("video/") { return "film" }
        return "doc"
    }
}

enum Emoji {
    static let quick = ["+1", "heart", "joy", "pray", "bow", "tada", "eyes", "white_check_mark",
                        "clap", "blush", "ok_hand", "raised_hands", "muscle", "fire", "thinking_face", "sob"]
    static let map: [String: String] = [
        "+1": "👍", "thumbsup": "👍", "-1": "👎", "heart": "❤️", "joy": "😂", "pray": "🙏", "bow": "🙇",
        "tada": "🎉", "eyes": "👀", "white_check_mark": "✅", "heavy_check_mark": "✔️", "clap": "👏",
        "blush": "😊", "smile": "😄", "smiley": "😃", "grinning": "😀", "laughing": "😆", "ok_hand": "👌",
        "raised_hands": "🙌", "muscle": "💪", "fire": "🔥", "thinking_face": "🤔", "sob": "😭",
        "cry": "😢", "100": "💯", "rocket": "🚀", "star": "⭐", "sparkles": "✨", "wave": "👋",
        "ok": "🆗", "ok_woman": "🙆", "no_good": "🙅", "sweat_smile": "😅", "slightly_smiling_face": "🙂",
        "relaxed": "☺️", "innocent": "😇", "sunglasses": "😎", "partying_face": "🥳", "heart_eyes": "😍",
        "pleading_face": "🥺", "scream": "😱", "astonished": "😲", "wink": "😉", "raised_hand": "✋",
        "point_up": "☝️", "bulb": "💡", "memo": "📝", "x": "❌", "warning": "⚠️", "coffee": "☕",
        "beers": "🍻", "sushi": "🍣", "tomato": "🍅", "zzz": "💤", "hugging_face": "🤗", "kissing_heart": "😘",
    ]
    /// ":+1::skin-tone-2:" style names -> emoji, or ":name:" for custom ones.
    static func display(_ name: String) -> String {
        let base = name.components(separatedBy: "::").first ?? name
        return map[base] ?? ":\(base):"
    }
}

struct EmojiPicker: View {
    let pick: (String) -> Void
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(34)), count: 8), spacing: 4) {
            ForEach(Emoji.quick, id: \.self) { name in
                Button { pick(name) } label: { Text(Emoji.display(name)).font(.title2) }
                    .buttonStyle(.plain).help(":\(name):")
            }
        }
        .padding(10)
    }
}

/// Text box for sending a message. With "Send in Japanese" on, you type in English,
/// review the Japanese translation, then send.
struct Composer: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("sendJapanese") private var sendJapanese = false
    let placeholder: String
    let threadTs: String?
    var onSent: (() -> Void)?

    @StateObject private var draft = Box("")
    @StateObject private var japanese = Box<String?>(nil)
    @StateObject private var busy = Box(false)
    @StateObject private var attachments = Box<[URL]>([])

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !attachments.value.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(attachments.value, id: \.self) { url in
                            HStack(spacing: 4) {
                                Image(systemName: "doc")
                                Text(url.lastPathComponent).lineLimit(1)
                                Button { attachments.value.removeAll { $0 == url } } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                            }
                            .font(.callout)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
            if let ja = japanese.value {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Japanese that will be sent (you can edit it):").font(.caption).foregroundStyle(.secondary)
                    TextField("", text: Binding(get: { ja }, set: { japanese.value = $0 }), axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...8)
                        .padding(8).background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button(action: pickFiles) { Image(systemName: "paperclip").font(.title3) }
                    .buttonStyle(.borderless)
                    .help("Attach files (or drag them here)")
                    .padding(.bottom, 6)
                    .disabled(busy.value)
                TextField(placeholder, text: $draft.value, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...8)
                    .padding(8)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .onChange(of: draft.value) { _, _ in japanese.value = nil }
                    .disabled(busy.value)
                VStack(alignment: .trailing, spacing: 6) {
                    Toggle("Send in Japanese", isOn: $sendJapanese)
                        .toggleStyle(.switch).controlSize(.mini).font(.caption)
                        .onChange(of: sendJapanese) { _, _ in japanese.value = nil }
                    Button(action: submit) {
                        if busy.value { ProgressView().controlSize(.small) }
                        else { Text(buttonTitle) }
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(busy.value || (draft.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                             && attachments.value.isEmpty))
                    .help("⌘↩")
                }
            }
        }
        .padding(12)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async {
                        if !attachments.value.contains(url) { attachments.value.append(url) }
                    }
                }
            }
            return true
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        if panel.runModal() == .OK {
            for url in panel.urls where !attachments.value.contains(url) { attachments.value.append(url) }
        }
    }

    private var hasText: Bool { !draft.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var buttonTitle: String {
        if sendJapanese && hasText && japanese.value == nil { return "Translate" }
        if japanese.value != nil { return "Send Japanese" }
        return "Send"
    }

    private func submit() {
        Task {
            busy.value = true
            defer { busy.value = false }
            if sendJapanese && hasText && japanese.value == nil {
                japanese.value = await model.japanese(for: draft.value)
                return
            }
            let text = hasText ? (japanese.value ?? draft.value) : ""
            let ok = attachments.value.isEmpty
                ? await model.send(text, threadTs: threadTs)
                : await model.sendFiles(attachments.value, comment: text, threadTs: threadTs)
            if ok {
                draft.value = ""
                japanese.value = nil
                attachments.value = []
                onSent?()
            }
        }
    }
}

struct ThreadView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showOriginal") private var showOriginal = true
    let parent: SlackMessage
    @StateObject private var replies = Box<[SlackMessage]>([])
    @StateObject private var loaded = Box(false)

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Thread").font(.title3.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(replies.value) { m in
                            MessageRow(message: m, showOriginal: showOriginal, onUpdate: { updated in
                                if let i = replies.value.firstIndex(where: { $0.id == updated.id }) {
                                    replies.value[i] = updated
                                }
                            })
                            .id(m.id)
                        }
                        if !loaded.value { ProgressView().frame(maxWidth: .infinity) }
                    }
                    .padding(.vertical, 12)
                }
                .onChange(of: replies.value.last?.id) { _, last in
                    if let last { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            StatusBar()
            Divider()
            Composer(placeholder: "Reply in thread", threadTs: parent.threadTs ?? parent.id) {
                Task { await reload() }
            }
        }
        .frame(width: 640, height: 600)
        .task { await reload() }
    }

    private func reload() async {
        replies.value = await model.thread(for: parent)
        loaded.value = true
    }
}

struct StatusBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let err = model.error {
            Label(err, systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.red)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(.bar)
        } else if !model.status.isEmpty {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(model.status).font(.callout).foregroundStyle(.secondary)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
        }
    }
}

// MARK: - Setup & settings

struct TokenForm: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var slack = Box("")
    @StateObject private var provider = Box(TranslationProvider.gemini)
    @StateObject private var gemini = Box("")
    @StateObject private var claude = Box("")

    private var keyMissing: Bool {
        (provider.value == .gemini ? gemini.value : claude.value)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            Section {
                SecureField("Slack user token (xoxp-…)", text: $slack.value)
            }
            Section {
                Picker("Translate with", selection: $provider.value) {
                    ForEach(TranslationProvider.allCases) { Text($0.label).tag($0) }
                }
                if provider.value == .gemini {
                    SecureField("Gemini API key", text: $gemini.value)
                    HStack(spacing: 4) {
                        Text("Free key:")
                        Link("aistudio.google.com/apikey", destination: URL(string: "https://aistudio.google.com/apikey")!)
                    }
                    .font(.caption)
                    Text("On Gemini's free tier, Google may use the messages you translate to improve its products, and daily limits apply.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    SecureField("Claude API key (sk-ant-…)", text: $claude.value)
                }
            } footer: {
                Text("Saved only on this Mac, in ~/Library/Application Support/EnglishSlack.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Save and connect") {
                    var c = model.config
                    c.slackToken = slack.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    c.provider = provider.value
                    c.geminiKey = gemini.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    c.claudeKey = claude.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    model.save(c)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!slack.value.hasPrefix("xoxp-") || keyMissing)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            slack.value = model.config.slackToken
            provider.value = model.config.provider
            gemini.value = model.config.geminiKey
            claude.value = model.config.claudeKey
        }
    }
}

struct SetupView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Welcome to English Slack").font(.largeTitle.bold())
            Text("Read your Slack messages in English. Japanese messages are translated automatically, and you can reply and react right here.")
                .foregroundStyle(.secondary)
            Link("How do I get these? Open the setup guide →",
                 destination: URL(string: "https://github.com/SajeebRay/english-slack#setup")!)
                .font(.callout)
            TokenForm()
        }
        .padding(28)
        .frame(maxWidth: 620)
    }
}

struct SettingsView: View {
    @AppStorage("notifyMode") private var notifyMode = NotifyMode.mentions.rawValue

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Notifications") {
                    Picker("Notify me about", selection: $notifyMode) {
                        ForEach(NotifyMode.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Text("Japanese messages are shown in English in the notification. Notifications work while English Slack is open, even with its window closed.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Send a test notification") {
                        Notifier.shared.post(title: "English Slack", body: "Notifications are working 🎉",
                                             channel: "", id: UUID().uuidString)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 190)
            TokenForm()
        }
        .padding()
    }
}
