import MailCore
import SwiftUI

@main
struct MailSiftApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("MailSift", id: "main") {
            RootView(app: delegate.app)
                .frame(minWidth: 600, minHeight: 560)
                .background(Theme.canvas)
                .onAppear { delegate.openMain = { openWindow(id: "main") } }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
    }
}

struct RootView: View {
    let app: AppModel
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system

    var body: some View {
        switch app.readiness {
        case .checking:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .importing:
            VStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(L("正在搬 Apple Mail 裡的信", "Bringing over your mail from Apple Mail")).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .needsSignIn:
            SignInView(app: app).id(language)
        case .failed(let message):
            Message(symbol: "exclamationmark.circle", text: message)
        case .ready:
            MainView(app: app)
        }
    }
}

/// First launch without any mail: one button to Google.
struct SignInView: View {
    let app: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Wordmark()
            Text(L("登入你的 Gmail", "Sign In to Your Gmail")).font(.system(size: 26, weight: .semibold))
            SignInButton(app: app, email: nil, label: L("用 Google 登入", "Sign In with Google"))
        }
        .frame(maxWidth: 440, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Starts sign-in in the browser; while that is open it says so and can be called off.
struct SignInButton: View {
    let app: AppModel
    /// The account to sign in to again; nil adds one.
    let email: String?
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if app.signingIn == email ?? "" {
                HStack(spacing: 10) {
                    Text(L("在瀏覽器裡完成登入", "Finish signing in in your browser")).foregroundStyle(Theme.muted)
                    Button(L("取消", "Cancel")) { app.cancelSignIn() }.buttonStyle(LineButtonStyle())
                }
            } else {
                Button(label) { app.signIn(email) }.buttonStyle(InkButtonStyle()).disabled(app.signingIn != nil)
            }
            if let error = app.signInError { Text(error).font(.system(size: 12)).foregroundStyle(Theme.flag).textSelection(.enabled) }
        }
    }
}

struct Wordmark: View {
    var compact = false

    var body: some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 4).fill(Theme.ink).frame(width: 14, height: 14)
            if !compact { Text("MailSift").font(.system(size: 15, weight: .bold)).tracking(-0.2) }
        }
    }
}

struct MainView: View {
    enum Pane: Hashable {
        case box(BrowseBox), drafts, spam, trash, settings

        static let mailboxes: [Pane] = [.box(.inbox), .box(.flagged), .box(.archive), .box(.sent), .drafts, .spam, .trash]

        var title: String {
            switch self {
            case .box(.inbox): "Inbox"
            case .box(.flagged): L("旗標", "Flagged")
            case .box(.archive): L("封存", "Archive")
            case .box(.sent): L("寄件備份", "Sent")
            case .box(.unread): L("未讀", "Unread")
            case .drafts: L("草稿", "Drafts")
            case .spam: L("垃圾郵件", "Junk")
            case .trash: L("垃圾桶", "Trash")
            case .settings: L("設定", "Settings")
            }
        }

        var symbol: String {
            switch self {
            case .box(.inbox): "tray"
            case .box(.flagged): "flag"
            case .box(.archive): "archivebox"
            case .box(.sent): "paperplane"
            case .box(.unread): "envelope.badge"
            case .drafts: "doc.text"
            case .spam: "xmark.bin"
            case .trash: "trash"
            case .settings: "gearshape"
            }
        }

        var key: KeyEquivalent {
            switch self {
            case .box(.inbox), .box(.unread): "1"  // unread is opened from Inbox, not the rail
            case .box(.flagged): "2"
            case .box(.archive): "3"
            case .box(.sent): "4"
            case .drafts: "5"
            case .spam: "6"
            case .trash: "7"
            case .settings: ","
            }
        }
    }

    private static var escapeMonitor: Any?
    let app: AppModel
    @State private var pane: Pane = .box(.inbox)
    /// The rail toggle: collapsed keeps only the icons.
    @State private var showRail = true
    /// Narrow window: the rail keeps only its icons.
    @State private var compactRail = false
    /// Inbox opened in the rail to pick accounts.
    @State private var showAccounts = false
    @State private var search: SearchModel
    @State private var trash: TrashModel
    @State private var spam: TrashModel
    @State private var drafts: TrashModel
    @State private var agent: AgentModel
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system

    init(app: AppModel) {
        self.app = app
        _trash = State(initialValue: TrashModel(app: app, role: .trash))
        _spam = State(initialValue: TrashModel(app: app, role: .spam))
        _drafts = State(initialValue: TrashModel(app: app, role: .drafts))
        let search = SearchModel(app: app)
        _search = State(initialValue: search)
        let agent = AgentModel(app: app, search: search)
        _agent = State(initialValue: agent)
        search.requestDraft = { agent.requestDraft($0) }
    }

    var body: some View {
        HStack(spacing: 0) {
            rail
            Rectangle().fill(Theme.hairline).frame(width: 1)
            Group {
                switch pane {
                case .box: SearchView(app: app, model: search)
                case .trash: TrashView(model: trash).id(Pane.trash)
                case .spam: TrashView(model: spam).id(Pane.spam)
                case .drafts: TrashView(model: drafts).id(Pane.drafts)
                case .settings: SettingsView(app: app, search: search)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .id(language)  // L() is read in body, so a language change redraws everything below
        .ignoresSafeArea(.container, edges: .top)
        .onGeometryChange(for: Bool.self) { $0.size.width < 900 } action: { compactRail = $0 }
        .onChange(of: pane) { if case .box(let b) = pane { search.box = b } }
        .onChange(of: search.box) { if case .box = pane { pane = .box(search.box) } }  // 顯示全部 and Esc switch boxes from the list
        .modifier(AgentDrawer(model: agent, hasMessage: search.message != nil) { id in
            // The current box, not Inbox: changing the box clears the selection.
            if case .box = pane {} else { pane = .box(search.box) }
            search.selection = id
        })
        .onChange(of: app.requestedMessage, initial: true) {
            guard let id = app.requestedMessage else { return }
            app.requestedMessage = nil
            pane = .box(.inbox)
            search.box = .inbox
            search.selection = id
        }
        .onAppear {
            // The window can close and open again; only its latest content listens.
            if let old = Self.escapeMonitor { NSEvent.removeMonitor(old) }
            Self.escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty
                else { return event }
                return escape(in: event.window) ? nil : event
            }
        }
        .overlay(alignment: .topLeading) {
            // Sits in the title bar row, right of the traffic lights.
            IconButton(symbol: "sidebar.left", help: showRail ? L("收起側邊欄", "Hide Sidebar") : L("展開側邊欄", "Show Sidebar")) {
                withAnimation(.easeInOut(duration: 0.2)) { showRail.toggle() }
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .padding(.leading, 76)
            .padding(.top, -26)
        }
    }

    /// Esc peels one layer: the assistant, then the open message, then the box over Inbox.
    /// Left alone while a sheet is up or text is mid-composition, and while typing unless the assistant is open.
    private func escape(in window: NSWindow?) -> Bool {
        guard let window, window.attachedSheet == nil else { return false }
        let editor = window.firstResponder as? NSTextView
        if editor?.hasMarkedText() == true { return false }
        if agent.isOpen { agent.isOpen = false; return true }
        guard editor == nil, case .box = pane else { return false }
        if search.selection != nil {
            search.selection = nil
        } else if search.box != .inbox {
            search.box = .inbox
        } else {
            return false
        }
        return true
    }

    private var iconsOnly: Bool { compactRail || !showRail }

    private var showsAccountToggle: Bool { !iconsOnly && search.accounts.count + search.syncingAccounts.count > 1 }

    private func railItem(_ p: Pane) -> some View {
        // The unread box is opened from Inbox, so Inbox stays selected over it.
        RailItem(title: p.title, symbol: p.symbol, selected: pane == p || p == .box(.inbox) && pane == .box(.unread),
                 compact: iconsOnly, badge: p == .box(.inbox) ? search.inboxUnread : 0,
                 badgeInset: p == .box(.inbox) && showsAccountToggle ? 18 : 0) { pane = p }
            .keyboardShortcut(p.key, modifiers: .command)
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 2) {
            Wordmark(compact: iconsOnly)
                .padding(.leading, 10)
                .padding(.top, 46)
                .padding(.bottom, 22)
            railItem(.box(.inbox))
                .overlay(alignment: .trailing) {
                    if showsAccountToggle {
                        Button { withAnimation(.easeInOut(duration: 0.15)) { showAccounts.toggle() } } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .rotationEffect(.degrees(showAccounts ? 90 : 0))
                                .foregroundStyle(pane == .box(.inbox) || pane == .box(.unread) ? Theme.paper : Theme.muted)
                                .frame(width: 28, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(showAccounts ? L("收起帳號", "Hide Accounts") : L("選擇帳號", "Choose Accounts"))
                    }
                }
            if showAccounts, !iconsOnly, search.accounts.count + search.syncingAccounts.count > 1 {
                ForEach(search.accounts, id: \.self) { account in
                    AccountItem(account: account, shown: !search.hiddenAccounts.contains(account),
                                isLast: search.accounts.allSatisfy { $0 == account || search.hiddenAccounts.contains($0) }) {
                        if search.hiddenAccounts.contains(account) {
                            search.hiddenAccounts.remove(account)
                        } else {
                            search.hiddenAccounts.insert(account)
                        }
                    }
                }
                ForEach(search.syncingAccounts, id: \.self) { SyncingAccountItem(account: $0) }
            }
            ForEach(Pane.mailboxes.dropFirst(), id: \.self, content: railItem)
            Spacer()
            railItem(.settings)
                .padding(.bottom, 14)
        }
        .padding(.horizontal, iconsOnly ? 8 : 12)
        .frame(width: iconsOnly ? 56 : Theme.railWidth, alignment: .leading)
        .frame(maxHeight: .infinity)
        .background(Theme.paper)
    }
}

/// An account under Inbox in the rail; checked accounts are shown in every box and in search.
private struct AccountItem: View {
    let account: String
    let shown: Bool
    /// The only account still shown: it can't be unchecked.
    let isLast: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: shown ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundStyle(shown ? Theme.ink : Theme.muted)
                    .frame(width: 16)
                Avatar(address: account, name: account, size: 16)
                    .opacity(shown ? 1 : 0.5)
                Text(account)
                    .font(.system(size: 12))
                    .foregroundStyle(shown ? Theme.ink : Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.leading, 20)
            .padding(.trailing, 6)
            .frame(height: 26)
            .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(shown && isLast)
        .help(account)
        .onHover { hovering = $0 }
    }
}

/// An account whose first mail is still on its way: listed so it's known to be coming, not yet selectable.
private struct SyncingAccountItem: View {
    let account: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini).frame(width: 16)
            Text(account).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Text(L("同步中", "Syncing")).font(.system(size: 11)).foregroundStyle(Theme.faint)
        }
        .padding(.leading, 20)
        .padding(.trailing, 6)
        .frame(height: 26)
        .help(L("\(account)：正在下載第一批信", "\(account): downloading its first mail"))
    }
}

private struct RailItem: View {
    let title: String
    let symbol: String
    let selected: Bool
    let compact: Bool
    /// Unread count shown right of the title.
    var badge = 0
    /// Room kept on the right for a control laid over the item.
    var badgeInset: CGFloat = 0
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13)).frame(width: 16)
                if !compact {
                    Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    Spacer()
                    if badge > 0 {
                        Text("\(badge)")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(selected ? Theme.paper.opacity(0.75) : Theme.muted)
                            .padding(.trailing, badgeInset)
                    }
                }
            }
            .foregroundStyle(selected ? Theme.paper : Theme.ink)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(selected ? Theme.ink : (hovering ? Theme.hover : .clear), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(compact ? title : "")
        .onHover { hovering = $0 }
    }
}
