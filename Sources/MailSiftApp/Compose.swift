import AppKit
import MailCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Mail on its way out. Each message waits a few seconds first, so it can still be taken back.
@MainActor @Observable
final class Outbox {
    enum State: Equatable { case waiting, sending, sent }

    private(set) var state: State?
    @ObservationIgnored private var waiting: (message: OutgoingMessage, app: AppModel, timer: Task<Void, Never>)?
    @ObservationIgnored private var sending = 0

    var busy: Bool { waiting != nil || sending > 0 }

    func send(_ message: OutgoingMessage, app: AppModel) {
        release()  // the one before has had its chance
        state = .waiting
        waiting = (message, app, Task {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { release() }
        })
    }

    /// Back to its window, unsent.
    func undo() {
        guard let w = waiting else { return }
        w.timer.cancel()
        waiting = nil
        state = nil
        ComposeWindow.open(w.message, app: w.app, changed: true)
    }

    private func release() {
        guard let w = waiting else { return }
        w.timer.cancel()
        waiting = nil
        state = .sending
        sending += 1
        Task {
            defer { sending -= 1 }
            do {
                guard let source = w.app.source else { return }
                try await source.send(w.message)
                guard waiting == nil else { return }
                state = .sent
                try? await Task.sleep(for: .seconds(2))
                if state == .sent { state = nil }
            } catch {
                if waiting == nil { state = nil }
                ComposeWindow.open(w.message, app: w.app, changed: true, error: error.localizedDescription)
            }
        }
    }

    /// Before quitting: what is waiting goes out now.
    func flush() async {
        release()
        for _ in 0..<300 where sending > 0 { try? await Task.sleep(for: .milliseconds(100)) }
    }
}

/// A window with one message being written. Closing it keeps the message as a Gmail draft.
@MainActor
final class ComposeWindow: NSObject, NSWindowDelegate {
    private static var all: [ComposeWindow] = []
    static var hasUnsaved: Bool { all.contains { $0.model.changed } }

    private let model: ComposeModel
    private let window: NSWindow

    static func open(_ message: OutgoingMessage, app: AppModel, changed: Bool = false, error: String? = nil) {
        let c = ComposeWindow(ComposeModel(message, app: app, changed: changed, error: error))
        all.append(c)
        c.window.makeKeyAndOrderFront(nil)
    }

    private init(_ model: ComposeModel) {
        self.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = model.message.subject.isEmpty ? L("新郵件", "New Message") : model.message.subject
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 460, height: 360)
        window.delegate = self
        window.contentView = NSHostingView(rootView: ComposeView(model: model).ignoresSafeArea())
        if let last = Self.all.last?.window { window.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 24, y: last.frame.maxY - 24)) } else { window.center() }
        model.close = { [weak self] in self?.window.close() }
    }

    func windowWillClose(_ notification: Notification) {
        Self.all.removeAll { $0 === self }
        if model.changed { Task { [model] in await model.saveDraft() } }
    }

    static func saveAll() async {
        for c in all where c.model.changed { await c.model.saveDraft() }
    }
}

@MainActor @Observable
final class ComposeModel {
    var message: OutgoingMessage { didSet { if message != oldValue { changed = true } } }
    /// Holds something not yet sent or saved.
    @ObservationIgnored var changed: Bool
    var error: String?
    var to: String { didSet { message.to = Self.split(to) } }
    var cc: String { didSet { message.cc = Self.split(cc) } }
    var bcc: String { didSet { message.bcc = Self.split(bcc) } }
    @ObservationIgnored let app: AppModel
    @ObservationIgnored var close: () -> Void = {}
    /// Everyone written to before, for completing addresses.
    @ObservationIgnored private(set) var known: [String] = []

    init(_ message: OutgoingMessage, app: AppModel, changed: Bool, error: String?) {
        self.message = message
        self.app = app
        self.changed = changed
        self.error = error
        to = message.to.joined(separator: ", ")
        cc = message.cc.joined(separator: ", ")
        bcc = message.bcc.joined(separator: ", ")
        if let lib = app.library { Task { known = await Task.detached { lib.correspondents().sorted() }.value } }
    }

    /// Splits at commas outside quotes: "Last, First" <a@b.com> is one address.
    static func split(_ s: String) -> [String] {
        var out: [String] = [], current = "", quoted = false
        for c in s {
            if c == "\"" { quoted.toggle() }
            if !quoted, c == "," || c == ";" || c == "，" { out.append(current); current = "" } else { current.append(c) }
        }
        return (out + [current]).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func matches(_ field: String) -> [String] {
        let word = (field.split(whereSeparator: { ",;，".contains($0) }).last.map(String.init) ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard word.count > 1, !field.hasSuffix(","), !field.hasSuffix(", ") else { return [] }
        return Array(known.filter { $0.contains(word) && $0 != word && !field.contains($0) }.prefix(5))
    }

    static func complete(_ field: String, with address: String) -> String {
        (split(field).dropLast() + [address]).joined(separator: ", ") + ", "
    }

    /// Addresses that can't be delivered to, such as a name without one.
    var invalid: [String] {
        (message.to + message.cc + message.bcc).filter { $0.range(of: #"^[^@]*?[^@\s<]+@[^@\s>]+\.[^@\s>]+>?$"#, options: .regularExpression) == nil }
    }

    func send() {
        error = nil
        guard !message.recipients.isEmpty else { error = L("還沒填收件者。", "Add a recipient first."); return }
        guard invalid.isEmpty else { error = L("這個地址不完整：\(invalid[0])", "This address isn’t complete: \(invalid[0])"); return }
        UserDefaults.standard.set(message.from, forKey: "lastSender")
        changed = false
        app.outbox.send(message, app: app)
        close()
    }

    func discard() {
        changed = false
        close()
    }

    func saveDraft() async {
        changed = false
        do { try await app.source?.saveDraft(message) } catch {
            ComposeWindow.open(message, app: app, changed: true, error: L("草稿沒存成：", "Couldn’t save the draft: ") + error.localizedDescription)
        }
    }

    func attach() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        message.attachments += panel.urls
    }
}

private struct ComposeView: View {
    @Bindable var model: ComposeModel
    @State private var showCc = false
    @State private var showQuote = false
    @FocusState private var focus: Field?
    enum Field { case to, cc, bcc, subject, body }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Spacer()
                IconButton(symbol: "trash", help: L("捨棄", "Discard")) { model.discard() }
                IconButton(symbol: "paperclip", help: L("加入附件（⇧⌘A）", "Attach Files (⇧⌘A)")) { model.attach() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Button(L("寄出", "Send")) { model.send() }
                    .buttonStyle(InkButtonStyle())
                    .keyboardShortcut(.return, modifiers: .command)
                    .help(L("寄出（⌘↩）", "Send (⌘↩)"))
                    .padding(.leading, 6)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            if let error = model.error {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.flag).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 8)
            }
            row(L("寄件者", "From")) {
                Picker("", selection: $model.message.from) {
                    ForEach(model.app.source?.senders() ?? [model.message.from], id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().fixedSize()
                Spacer()
                if !showCc { Button(L("副本", "Cc")) { showCc = true }.buttonStyle(.plain).foregroundStyle(Theme.muted).pointerStyle(.link) }
            }
            addresses(L("收件者", "To"), $model.to, .to)
            if showCc {
                addresses(L("副本", "Cc"), $model.cc, .cc)
                addresses(L("密件副本", "Bcc"), $model.bcc, .bcc)
            }
            row(L("主旨", "Subject")) { TextField("", text: $model.message.subject).textFieldStyle(.plain).focused($focus, equals: .subject) }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TextEditor(text: $model.message.body)
                        .font(.system(size: 14)).lineSpacing(4).scrollContentBackground(.hidden).scrollDisabled(true)
                        .focused($focus, equals: .body)
                        .frame(minHeight: 160)
                    if !model.message.attachments.isEmpty { files }
                    if !model.message.quoteIntro.isEmpty { quote }
                }
                .overlayScroller()
                .padding(.horizontal, 15)
                .padding(.vertical, 14)
            }
        }
        .font(.system(size: 13))
        .background(Theme.canvas)
        .dropDestination(for: URL.self) { urls, _ in
            model.message.attachments += urls.filter(\.isFileURL)
            return true
        }
        .onAppear {
            showCc = !model.cc.isEmpty || !model.bcc.isEmpty
            focus = model.to.isEmpty ? .to : .body
        }
    }

    private func row(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(label).foregroundStyle(Theme.muted).frame(width: 56, alignment: .leading)
                content()
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 36)
            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.horizontal, 20)
        }
    }

    private func addresses(_ label: String, _ text: Binding<String>, _ field: Field) -> some View {
        VStack(spacing: 0) {
            row(label) { TextField("", text: text, axis: .vertical).textFieldStyle(.plain).lineLimit(1...4).focused($focus, equals: field) }
            if focus == field {
                ForEach(model.matches(text.wrappedValue), id: \.self) { address in
                    Button { text.wrappedValue = ComposeModel.complete(text.wrappedValue, with: address) } label: {
                        Text(address).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 86).frame(height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).background(Theme.fill).pointerStyle(.link)
                }
            }
        }
    }

    private var files: some View {
        FlowLayout(spacing: 8) {
            ForEach(model.message.attachments, id: \.self) { url in
                HStack(spacing: 6) {
                    Image(systemName: "doc").foregroundStyle(Theme.muted)
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220)
                    Button { model.message.attachments.removeAll { $0 == url } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                        .buttonStyle(.plain).help(L("移除附件", "Remove Attachment")).pointerStyle(.link)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .hairlineBorder()
            }
        }
        .padding(.leading, 5)
    }

    private var quote: some View {
        VStack(alignment: .leading, spacing: 8) {
            IconButton(symbol: "ellipsis", help: showQuote ? L("收合原信", "Hide Original") : L("顯示原信", "Show Original"), active: showQuote) { showQuote.toggle() }
            if showQuote {
                Text(model.message.quoteIntro + "\n\n" + String(model.message.quoteText.prefix(20_000)))
                    .foregroundStyle(Theme.muted).textSelection(.enabled)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.hairline).frame(width: 2) }
            }
        }
        .padding(.leading, 5)
    }
}
