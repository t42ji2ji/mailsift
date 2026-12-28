import AppKit
import MailCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    static let loadRemoteKey = "loadRemoteContent"
    let app: AppModel
    let search: SearchModel
    @AppStorage(loadRemoteKey) private var loadRemote = true
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                Text(L("設定", "Settings")).font(.system(size: 26, weight: .semibold)).tracking(-0.4)
                VStack(alignment: .leading, spacing: 14) {
                    Eyebrow(L("語言", "Language"))
                    Picker(L("介面語言", "Interface language"), selection: $language) {
                        ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                AccountSettings(app: app)
                NotificationSettings(app: app, search: search)
                VStack(alignment: .leading, spacing: 14) {
                    Eyebrow(L("郵件內容", "Message Content"))
                    Toggle(isOn: $loadRemote) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("自動載入遠端內容", "Load remote content automatically")).font(.system(size: 13, weight: .medium))
                            Text(L("郵件裡的圖片、樣式和字型直接從寄件方的伺服器載入，對方會看到你的 IP 和讀信時間。關閉後，每封信可以用工具列的圖片按鈕個別載入。", "Images, styles and fonts in messages load straight from the sender’s servers, which lets the sender see your IP address and when you read. When this is off, you can load them for one message at a time with the image button in the toolbar."))
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.switch)
                }
                CategorySettings(search: search)
                FoldRuleSettings(search: search)
                IndexSettings(app: app)
                AgentSetupSettings()
            }
            .overlayScroller()
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.top, 44)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AccountSettings: View {
    let app: AppModel
    @State private var removing: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow(L("帳號", "Accounts"))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(app.accountStates.keys.sorted(), id: \.self) { email in
                    HStack(spacing: 10) {
                        Avatar(address: email, name: email, size: 18)
                        Text(email).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        state(email)
                        IconButton(symbol: "trash", help: L("從這台 Mac 移除", "Remove from This Mac")) { removing = email }
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 42)
                }
            }
            .hairlineBorder()
            SignInButton(app: app, email: nil, label: L("新增 Gmail 帳號", "Add Gmail Account"))
        }
        .confirmationDialog(L("從這台 Mac 移除 \(removing ?? "")？", "Remove \(removing ?? "") from this Mac?"),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(L("移除", "Remove"), role: .destructive) { if let removing { app.remove(removing) } }
        } message: {
            Text(L("Gmail 上的信不受影響。", "Your mail at Gmail isn’t affected."))
        }
    }

    @ViewBuilder private func state(_ email: String) -> some View {
        switch app.accountStates[email] {
        case .live:
            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .green).help(L("即時收信中", "Receiving mail as it arrives"))
        case .syncing(let done, let total):
            Text("\(Fmt.count(done)) / \(Fmt.count(total))").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted)
            ThinProgress(value: total > 0 ? Double(done) / Double(total) : 0).frame(width: 80, height: 3)
        case .connecting, nil:
            Text(L("連線中", "Connecting")).font(.system(size: 11)).foregroundStyle(Theme.muted)
        case .offline(let why):
            Text(L("連不上，稍後重試", "Can’t connect, will retry")).font(.system(size: 11)).foregroundStyle(Theme.flag).help(why)
        case .signedOut:
            if app.signingIn == email {
                Text(L("在瀏覽器裡完成登入", "Finish in your browser")).font(.system(size: 11)).foregroundStyle(Theme.muted)
                Button(L("取消", "Cancel")) { app.cancelSignIn() }.buttonStyle(LineButtonStyle())
            } else {
                Button(L("登入", "Sign In")) { app.signIn(email) }.buttonStyle(LineButtonStyle()).disabled(app.signingIn != nil)
            }
        }
    }
}

/// Which new mail notifies, and whether MailSift runs from login so it can.
private struct NotificationSettings: View {
    let app: AppModel
    let search: SearchModel
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var claudeMissing = false

    var body: some View {
        @Bindable var notifier = app.notifier
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow(L("通知", "Notifications"))
            Toggle(isOn: $notifier.enabled) { Text(L("有新信時通知", "Notify me of new mail")).font(.system(size: 13, weight: .medium)) }
                .toggleStyle(.switch)
            if notifier.enabled {
                if notifier.denied {
                    HStack(spacing: 10) {
                        Text(L("macOS 目前不允許 MailSift 通知", "macOS isn’t letting MailSift notify you")).font(.system(size: 12)).foregroundStyle(Theme.flag)
                        Button(L("打開系統設定", "Open System Settings")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=app.dorara.mailsift")!)
                        }
                        .buttonStyle(LineButtonStyle())
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(search.categories + [.other]) { c in
                        Toggle(c.displayName, isOn: Binding(get: { !notifier.muted.contains(c.id) }, set: { on in
                            if on { notifier.muted.remove(c.id) } else { notifier.muted.insert(c.id) }
                        }))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 13))
                    }
                }
                if !notifier.quiet.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("這些信不通知", "Never notify for")).font(.system(size: 13, weight: .medium))
                        RuleList(rules: notifier.quiet) { rule in notifier.quiet.removeAll { $0.id == rule.id } }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        BrandLogo(backend: .claude, size: 13)
                        Text(L("用 Claude 整理成一句中文重點", "Sum up in one line with Claude")).font(.system(size: 13, weight: .medium))
                    }
                    Text(L("勾選的帳號，新信內容會透過你的 Claude Code 送到 Anthropic。驗證碼和登入通知不會送出。", "For the accounts you tick, new mail goes to Anthropic through your Claude Code. Verification codes and sign-in alerts are never sent."))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(app.accountStates.keys.sorted(), id: \.self) { email in
                        Toggle(email, isOn: Binding(get: { notifier.summarized.contains(email) }, set: { on in
                            if on { notifier.summarized.insert(email) } else { notifier.summarized.remove(email) }
                        }))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 13))
                    }
                    if claudeMissing, !notifier.summarized.isEmpty {
                        Text(AgentModel.missing(.claude)).font(.system(size: 12)).foregroundStyle(Theme.flag)
                    }
                }
            }
            Toggle(isOn: Binding(get: { atLogin }, set: { on in
                if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                atLogin = SMAppService.mainApp.status == .enabled
            })) { Text(L("登入 Mac 時自動啟動", "Open at login")).font(.system(size: 13, weight: .medium)) }
                .toggleStyle(.switch)
        }
        .task { await notifier.refreshPermission() }
        .task { claudeMissing = await AgentModel.findLaunchers()[.claude] == nil }
    }
}

/// Order (drag), visibility and custom categories for the chips over the list.
private struct CategorySettings: View {
    let search: SearchModel
    @State private var items: [MailCategory] = []
    /// The custom category in the form: an existing id, or nil for a new one.
    @State private var editing: String?
    @State private var formOpen = false
    @State private var name = ""
    @State private var detail = ""
    private static let rowHeight: CGFloat = 38

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow(L("分類", "Categories"))
            Text(L("拖曳調整順序。隱藏只是不顯示標籤；新增或修改描述後，所有信會重新分類一次。", "Drag to reorder. Hiding only hides the label; adding a category or changing a description sorts all mail again."))
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(items) { row($0) }
                    .onMove { from, to in
                        items.move(fromOffsets: from, toOffset: to)
                        search.saveCategories(items)
                    }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .frame(height: CGFloat(items.count) * Self.rowHeight)
            .hairlineBorder()
            if formOpen { form } else {
                Button(L("新增分類", "Add Category")) { open(nil) }.buttonStyle(LineButtonStyle())
            }
        }
        .onAppear { items = search.library?.categories() ?? search.categories }
    }

    private func row(_ c: MailCategory) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").font(.system(size: 11)).foregroundStyle(Theme.faint)
            Text(c.displayName).font(.system(size: 13, weight: .medium)).foregroundStyle(c.hidden ? Theme.faint : Theme.ink)
            if !c.isBuiltIn {
                Text(c.description).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            if !c.isBuiltIn {
                IconButton(symbol: "pencil", help: L("編輯", "Edit")) { open(c) }
                IconButton(symbol: "trash", help: L("刪除", "Delete")) { update { $0.removeAll { $0.id == c.id } } }
            }
            IconButton(symbol: c.hidden ? "eye.slash" : "eye", help: c.hidden ? L("顯示標籤", "Show Label") : L("隱藏標籤", "Hide Label")) {
                update { list in
                    if let i = list.firstIndex(where: { $0.id == c.id }) { list[i].hidden.toggle() }
                }
            }
        }
        .frame(height: Self.rowHeight)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            field(L("名稱", "Name")) {
                TextField("", text: $name, prompt: Text(L("例如：學校", "e.g. School")))
            }
            field(L("描述", "Description")) {
                TextField("", text: $detail, prompt: Text(L("例如：學校課程、作業繳交、期中考、教授與助教公告、選課 course, assignment, exam", "e.g. course, assignment, exam, syllabus, professor and TA announcements, enrollment")), axis: .vertical)
                    .lineLimit(3...6)
            }
            Text(L("寫這類信裡真的會出現的字：常見主旨、寄件單位、服務名稱，中英文都放。具體的詞比多更重要，別寫到其他分類也會出現的字，例如「通知」「更新」。", "Write words that really appear in this kind of mail: common subjects, senders, service names, in every language your mail uses. Specific words matter more than many; avoid words other categories share, like “notice” or “update”."))
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(editing == nil ? L("新增", "Add") : L("儲存", "Save")) { save() }
                    .buttonStyle(InkButtonStyle())
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || detail.trimmingCharacters(in: .whitespaces).isEmpty)
                Button(L("取消", "Cancel")) { formOpen = false }.buttonStyle(LineButtonStyle())
            }
        }
        .padding(16)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))
    }

    private func field(_ label: String, @ViewBuilder _ input: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted)
            input()
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: Theme.radius))
                .hairlineBorder()
        }
    }

    private func open(_ c: MailCategory?) {
        editing = c?.id
        name = c?.name ?? ""
        detail = c?.description ?? ""
        formOpen = true
    }

    private func save() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        update { list in
            if let id = editing, let i = list.firstIndex(where: { $0.id == id }) {
                list[i].name = name
                list[i].description = detail
            } else {
                list.append(MailCategory(name: name, description: detail))
            }
        }
        formOpen = false
    }

    private func update(_ change: (inout [MailCategory]) -> Void) {
        change(&items)
        search.saveCategories(items)
    }
}

/// Groupings for unread mail; the assistant proposes them, here they can be read and deleted.
private struct FoldRuleSettings: View {
    let search: SearchModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow(L("未讀分組", "Unread Grouping"))
            Text(L("符合規則的未讀信收成一列，可以一次標為已讀。請 AI 助理整理未讀信，它會提議規則。", "Unread mail matching a rule folds into one row you can mark as read at once. Ask the AI assistant to tidy your unread mail and it will propose rules."))
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: Binding(get: { search.foldByCompany }, set: { search.foldByCompany = $0 })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("同一家公司的通知收成一列", "Group notices from the same company")).font(.system(size: 13, weight: .medium))
                    Text(L("同一天、同一家公司自動寄來的信不論主旨都收在一起，例如交易所的入金、買單、到帳通知。關閉後只收主旨相同的。", "Automated mail from one company on the same day folds together whatever the subject, like an exchange’s deposit, order and payout notices. When off, only messages with the same subject fold."))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            if !search.foldRules.isEmpty {
                RuleList(rules: search.foldRules) { rule in search.saveFoldRules(search.foldRules.filter { $0.id != rule.id }) }
            }
        }
    }
}

private struct RuleList: View {
    let rules: [FoldRule]
    let delete: (FoldRule) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rules) { rule in
                HStack(spacing: 10) {
                    Text(rule.name).font(.system(size: 13, weight: .medium))
                    Text(rule.summary).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                    Spacer(minLength: 8)
                    IconButton(symbol: "trash", help: L("刪除", "Delete")) { delete(rule) }
                }
                .padding(.horizontal, 10)
                .frame(height: 38)
            }
        }
        .hairlineBorder()
    }
}

/// How much of the mail has a semantic index, and a manual resync.
private struct IndexSettings: View {
    let app: AppModel

    var body: some View {
        let s = app.status
        let share = s.totalMessages > 0 ? Double(s.vectorIndexed) / Double(s.totalMessages) : 0
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow(L("索引", "Index"))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(Int((share * 100).rounded(.down)))%")
                    .font(.system(size: 24, weight: .semibold).monospacedDigit())
                    .tracking(-0.5)
                Text(detail(s)).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer(minLength: 8)
                Button(L("重新同步", "Resync")) { app.resync() }.buttonStyle(LineButtonStyle())
            }
            ThinProgress(value: share).frame(height: 3)
        }
    }

    private func detail(_ s: IndexStatus) -> String {
        if case .loading = app.model { return L("搜尋模型" + Fmt.model(app.model), "Search model: " + Fmt.model(app.model)) }
        if case .failed = app.model { return Fmt.model(app.model) }
        return L("\(Fmt.phase(s.phase)) · \(Fmt.count(s.vectorIndexed)) / \(Fmt.count(s.totalMessages)) 封", "\(Fmt.phase(s.phase)) · \(Fmt.count(s.vectorIndexed)) / \(Fmt.count(s.totalMessages)) " + (s.totalMessages == 1 ? "message" : "messages"))
    }
}

/// One copy per agent: English instructions to paste into Claude Code or Codex, which add
/// MailSift as an MCP server themselves and learn what its tools are for.
private struct AgentSetupSettings: View {
    @State private var copied: AgentBackend?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow(L("連接 Claude Code · Codex", "Connect Claude Code · Codex"))
            Text(L("複製後貼進 Claude Code 或 Codex 的對話，它會自己把 MailSift 接成 MCP server，之後在任何資料夾都能用語意搜尋、讀你的信。MailSift 開著時搜尋最快。", "Copy and paste into a Claude Code or Codex conversation; it adds MailSift as an MCP server itself, then can search your mail by meaning and read it from any folder. Search is fastest while MailSift is open."))
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(AgentBackend.allCases, id: \.self) { backend in
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(AgentSetup.prompt(for: backend), forType: .string)
                        copied = backend
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            if copied == backend { copied = nil }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if copied == backend { Image(systemName: "checkmark") } else { BrandLogo(backend: backend, size: 13) }
                            Text(copied == backend ? L("已複製", "Copied") : L("複製給 \(backend.title)", "Copy for \(backend.title)"))
                        }
                    }
                    .buttonStyle(LineButtonStyle())
                }
            }
        }
    }
}

enum AgentSetup {
    static func addCommand(for backend: AgentBackend) -> String {
        switch backend {
        case .claude: "claude mcp add --scope user mailsift -- \(CLIPath.quoted) mcp"
        case .codex: "codex mcp add mailsift -- \(CLIPath.quoted) mcp"
        }
    }

    static func prompt(for backend: AgentBackend) -> String {
        """
        I use MailSift, a Mac app that indexes all of my Gmail locally: every message is embedded on this Mac \
        (EmbeddingGemma 2) for semantic search, alongside a keyword index and topic categories. Please connect it as an \
        MCP server by running this in the shell:

        \(addCommand(for: backend))

        Then, whenever I ask about my email, use its tools instead of guessing:
        - search_mail: search by meaning. Describe what the message is about in any language; it doesn't need the exact words.
        - list_recent: recent mail by time, with filters for newsletters, known senders, replied and awaiting a reply.
        - read_mail / read_thread: read one message, or the whole conversation it belongs to.
        - list_senders: who sends the most and how much of it stays unread, for cleanup.
        - index_status: how much of the mailbox is indexed so far.
        - preview_action, then perform_action: archive, trash, flag or mark read. Always show me the preview and wait \
        for my confirmation before perform_action.

        Without MCP, the same index answers from the shell: \(CLIPath.quoted) search "<what you're looking for>" --json
        Searches are fastest while MailSift is open, and it has to be open for perform_action.
        """
    }
}

enum CLIPath {
    /// The CLI shipped in Contents/Helpers; when running unbundled, the build directory's.
    static let url: URL = {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/mailsift")
        if FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        return Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("mailsift")
    }()

    static var quoted: String { "\"\(url.path)\"" }
}
