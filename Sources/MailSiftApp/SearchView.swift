import MailCore
import SwiftUI

struct SearchView: View {
    let app: AppModel
    @Bindable var model: SearchModel
    @State private var hasText = false
    @State private var clearToken = 0
    /// Too narrow for list and message side by side: the open message slides over the list.
    @State private var narrow = false

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    searchBar
                    SignInNotice(app: app)
                    if model.query.isEmpty, !model.categoryCounts.isEmpty { categoryBar }
                    results
                        .animation(.easeInOut(duration: 0.22), value: model.box)
                }
                .frame(minWidth: 320, idealWidth: 400, maxWidth: narrow ? .infinity : 460)
                .background(Theme.paper)
                .overlay(alignment: .bottom) {
                    if let undo = model.undo {
                        UndoPill(text: undo.status ?? (undo.action == .junk ? L("已標為垃圾郵件", "Marked as junk") : L("已移到垃圾桶", "Moved to Trash")),
                                 done: undo.done, help: L("移回收件匣（⌘Z）", "Move Back to Inbox (⌘Z)"),
                                 action: undo.status == nil ? { model.undoLast() } : nil)
                            .padding(.bottom, 16)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if let sending = app.outbox.state {
                        UndoPill(text: sending == .sent ? L("已寄出", "Sent") : L("寄出中…", "Sending…"), done: sending == .sent,
                                 help: L("不寄了，回到編輯（⌘Z）", "Don’t Send, Go Back to Editing (⌘Z)"),
                                 action: sending == .waiting ? { app.outbox.undo() } : nil)
                            .padding(.bottom, 16)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.2), value: model.undo)
                .animation(.easeOut(duration: 0.2), value: app.outbox.state)

                if !narrow {
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                    MessageDetailView(model: model)
                        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.canvas)
                }
            }

            if narrow, model.selection != nil {
                MessageDetailView(model: model, onBack: { model.selection = nil })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.canvas)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.easeOut(duration: 0.25), value: narrow && model.selection != nil)
        .onGeometryChange(for: Bool.self) { $0.size.width < 720 } action: { narrow = $0 }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.muted)
            IMESearchField(prompt: L("用一句話描述你要找的信", "Describe the mail you’re looking for"), clearToken: clearToken, onEdit: { hasText = $0 }) { model.submit($0) }
                .frame(height: 22)
            Spinner(app: app, model: model)
            if hasText {
                Button { clearToken += 1 } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(Theme.faint)
                }
                .buttonStyle(.plain)
                .help(L("清除", "Clear"))
                .keyboardShortcut(.escape, modifiers: [])
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .trailing) {
            HStack(spacing: 2) {
                IconButton(symbol: "arrow.clockwise", help: L("立即收信並重新整理（⇧⌘N）", "Get New Mail and Refresh (⇧⌘N)")) { app.refreshNow() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(app.status.phase == .syncing)
                IconButton(symbol: "square.and.pencil", help: L("新郵件（⌘N）", "New Message (⌘N)")) { app.newMessage() }
                    .keyboardShortcut("n", modifiers: .command)
            }
            .offset(x: 70)
        }
        .padding(.leading, 14)
        .padding(.trailing, 84)
        .padding(.top, 42)
        .padding(.bottom, 8)
        .task(id: app.indexRevision) {
            model.loadRecent()
            model.refreshThread()
        }
    }

    @ViewBuilder private var results: some View {
        if let error = model.searchError {
            Message(symbol: "exclamationmark.circle", text: error)
        } else if model.query.isEmpty {
            // Inbox is the bottom layer and never leaves; other boxes slide in over it and back out.
            ZStack {
                HitList(model: model, sections: inboxSections, showMatch: false, active: model.box == .inbox)
                    .animation(.easeInOut(duration: 0.25), value: model.unread.map(\.id))
                if model.box != .inbox {
                    VStack(spacing: 0) {
                        backRow
                        HitList(model: model, sections: DateSection.group(model.recent, fold: model.box == .unread), showMatch: false)
                    }
                    .background(Theme.paper)
                    .id(model.box)
                    .transition(.move(edge: .trailing))
                    .zIndex(1)
                }
            }
        } else if model.hits.isEmpty, !model.searching {
            Message(symbol: "tray", text: L("沒有結果", "No Results"))
        } else {
            VStack(spacing: 0) {
                sortRow
                HitList(model: model, sections: model.newestFirst
                    ? DateSection.group(model.hits.sorted { $0.meta.date > $1.meta.date }, fold: true)
                    : [DateSection(title: "", hits: model.hits, fold: true)], showMatch: true)
            }
        }
    }

    /// Result count, and whether this search's results run by relevance or newest first.
    private var sortRow: some View {
        HStack(spacing: 6) {
            Eyebrow(L("\(model.hits.count) 封結果", model.hits.count == 1 ? "1 result" : "\(model.hits.count) results"))
            Spacer()
            CategoryChip(name: L("相關", "Relevance"), count: nil, selected: !model.newestFirst) { model.newestFirst = false }
                .help(L("依相關程度排序", "Sort by relevance"))
            CategoryChip(name: L("最新", "Newest"), count: nil, selected: model.newestFirst) { model.newestFirst = true }
                .help(L("依日期排序，最新的在上面", "Sort by date, newest first"))
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    /// Topic chips over the list; picking one narrows every box to it, picking it again shows all.
    private var categoryBar: some View {
        CategoryBar(model: model).padding(.bottom, 6)
    }

    private var backRow: some View {
        Button { model.box = .inbox } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                Text(model.box == .unread ? L("未讀", "Unread") : model.box == .flagged ? L("旗標", "Flagged") : model.box == .sent ? L("寄件備份", "Sent") : L("封存", "Archive")).font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 18)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("回到 Inbox（Esc）", "Back to Inbox (Esc)"))
    }

    /// Unread mail on top, then flagged mail pinned (its first rows), then the rest of the inbox by date.
    private var inboxSections: [DateSection] {
        let unread = model.unread.isEmpty ? [] : [DateSection(title: L("未讀", "Unread"), hits: model.unread, total: model.unreadCount,
                                                                    more: (SearchModel.unreadPreview, .unread), fold: true)]
        let pinned = model.pinned.isEmpty ? [] : [DateSection(title: L("旗標", "Flagged"), hits: model.pinned, more: (3, .flagged))]
        return unread + pinned + DateSection.group(model.feed)
    }
}

/// Scrolls sideways by dragging with the mouse as well as by trackpad, with no scroll bar.
/// Its own view so that progress reports during indexing redraw only this, not the list.
private struct Spinner: View {
    let app: AppModel
    let model: SearchModel

    var body: some View {
        if model.searching || model.pendingLoads > 0 || app.status.phase == .syncing { ProgressView().controlSize(.mini) }
    }
}

private struct CategoryBar: View {
    let model: SearchModel
    @State private var position = ScrollPosition()
    @State private var offset: CGFloat = 0
    @State private var maxOffset: CGFloat = 0
    @State private var dragStart: CGFloat?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                CategoryChip(name: L("全部", "All"), count: nil, selected: model.category == nil) { pick(nil) }
                ForEach(model.categories.filter { !$0.hidden && (model.categoryCounts[$0.id, default: 0] > 0 || model.category == $0.id) }) { c in
                    CategoryChip(name: c.displayName, count: model.categoryCounts[c.id, default: 0], selected: model.category == c.id) {
                        pick(model.category == c.id ? nil : c.id)
                    }
                }
            }
            .padding(.horizontal, 14)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: [CGFloat].self) { g in
            [g.contentOffset.x, max(0, g.contentSize.width - g.containerSize.width)]
        } action: { _, v in
            offset = v[0]
            maxOffset = v[1]
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 4)
                .onChanged { drag in
                    let start = dragStart ?? offset
                    dragStart = start
                    position.scrollTo(x: min(max(start - drag.translation.width, 0), maxOffset))
                }
                .onEnded { drag in
                    // Coasts on to where the release velocity would carry it.
                    let target = (dragStart ?? offset) - drag.predictedEndTranslation.width
                    withAnimation(.easeOut(duration: 0.5)) { position.scrollTo(x: min(max(target, 0), maxOffset)) }
                    // Cleared after the release, so a drag ending on a chip does not also pick it.
                    DispatchQueue.main.async { dragStart = nil }
                }
        )
    }

    private func pick(_ category: String?) {
        guard dragStart == nil else { return }
        model.category = category
    }
}

private struct CategoryChip: View {
    let name: String
    let count: Int?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(name).font(.system(size: 12, weight: .medium))
                if let count {
                    Text(Fmt.count(count)).font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(selected ? Theme.paper.opacity(0.7) : Theme.faint)
                }
            }
            .foregroundStyle(selected ? Theme.paper : Theme.ink)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(selected ? Theme.ink : Theme.fill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A titled group of hits.
struct DateSection: Identifiable {
    let title: String
    let hits: [SearchHit]
    /// How many there are when `hits` holds only the first of them.
    var total: Int?
    /// Shows its first `preview` rows and a "顯示全部" that opens the whole box.
    var more: (preview: Int, opens: BrowseBox)?
    /// Mail from one sender with one subject folds into a single row (unread mail: repeated notices; search results:
    /// monthly statements, numbered receipts).
    var fold = false
    var id: String { title }
    var count: Int { max(total ?? 0, hits.count) }

    /// 今天 / 昨天 / 本週 / 本月 / 更早, newest first, empty groups dropped.
    static func group(_ hits: [SearchHit], fold: Bool = false, now: Date = .now) -> [DateSection] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let bounds: [(String, Date)] = [
            (L("今天", "Today"), today),
            (L("昨天", "Yesterday"), cal.date(byAdding: .day, value: -1, to: today)!),
            (L("本週", "This Week"), cal.date(byAdding: .day, value: -7, to: today)!),
            (L("本月", "This Month"), cal.date(byAdding: .day, value: -30, to: today)!),
            (L("更早", "Earlier"), .distantPast),
        ]
        var buckets = Array(repeating: [SearchHit](), count: bounds.count)
        for hit in hits {
            let i = bounds.firstIndex { hit.meta.date >= $0.1 } ?? bounds.count - 1
            buckets[i].append(hit)
        }
        return zip(bounds, buckets).compactMap { $1.isEmpty ? nil : DateSection(title: $0.0, hits: $1, fold: fold) }
    }
}

/// Sectioned, keyboard-navigable list. While browsing it pages in more mail at the end; the pinned section shows
/// unread and flagged sections show their first rows and "顯示全部" opens their box over it.
private struct HitList: View {
    @Bindable var model: SearchModel
    let sections: [DateSection]
    let showMatch: Bool
    /// False while covered by another box: it keeps its place but takes no focus or keys.
    var active = true
    @FocusState private var focused: Bool
    /// Folded groups opened to show their messages, by group key.
    @State private var expanded: Set<String> = []
    /// Messages sliding out after Mark All Read, before they leave the list.
    @State private var leaving: Set<Int64> = []

    /// A row of the list: one message, or several from one sender with one subject (or under one of the user's
    /// fold rules, named) under the newest of them.
    private enum Entry: Identifiable {
        case one(SearchHit)
        case group(String, [SearchHit], name: String?)
        var id: String {
            switch self {
            case .one(let hit): "\(hit.id)"
            case .group(let key, _, _): key
            }
        }
        var hits: [SearchHit] {
            switch self {
            case .one(let hit): [hit]
            case .group(_, let hits, _): hits
            }
        }
    }

    private func entries(_ section: DateSection) -> [Entry] {
        guard section.fold else { return section.hits.map(Entry.one) }
        // The user's fold rules are for unread mail; search results fold only by sender and subject.
        let rules = showMatch ? [] : model.foldRules
        // In search results subjects fold when they differ only in numbers (對帳單 2026年09月, receipt #2901-…) or in a
        // character or two (您的／你的 Apple 收據): the same mail, reworded over the years.
        var seen: [String: [String]] = [:]  // sender → subjects that start a group
        var keys: [Int64: String] = [:]
        for hit in section.hits {
            let m = hit.meta
            if let rule = rules.first(where: { $0.matches(m) }) { keys[hit.id] = "rule:\(rule.id)"; continue }
            let sender = Self.foldSender(m.senderAddress)
            guard showMatch else {
                // Unread: a company's automated mail from one day folds whatever the subject (OKX: deposit received,
                // purchase done, transfer on its way); people's mail folds only by subject. TestFlight's build notices
                // stay apart from Apple's other mail, which they would bury.
                if model.foldByCompany, MailLibrary.isAutomated(m.senderAddress), let domain = sender.split(separator: "@").last {
                    let company = m.senderName.hasSuffix("TestFlight") ? "testflight" : domain
                    keys[hit.id] = "@\(company)\n\(Calendar.current.startOfDay(for: m.date).timeIntervalSince1970)"
                } else {
                    keys[hit.id] = sender + "\n" + m.subject
                }
                continue
            }
            let subject = m.subject.replacingOccurrences(of: "[0-9][-0-9/.,:]*", with: "#", options: .regularExpression)
            let same = seen[sender, default: []].first { Self.nearlySame($0, subject) }
            if same == nil { seen[sender, default: []].append(subject) }
            keys[hit.id] = sender + "\n" + (same ?? subject)
        }
        func key(_ m: MessageMeta) -> String { keys[m.id]! }
        var members: [String: [SearchHit]] = [:]
        for hit in section.hits { members[key(hit.meta), default: []].append(hit) }
        var placed = Set<String>()
        return section.hits.compactMap { hit in
            let k = key(hit.meta)
            guard let group = members[k], group.count > 1 else { return .one(hit) }
            let name = rules.first { "rule:\($0.id)" == k }?.name
            // A search group stands where its best match ranks and opens newest first.
            let shown = showMatch ? group.sorted { $0.meta.date > $1.meta.date } : group
            return placed.insert(k).inserted ? .group(k, shown, name: name) : nil
        }
    }

    /// One sender for folding: a company's mail from rotating hosts (noreply@mailer1.okx.com, noreply@service3.okx.com)
    /// counts as one.
    private static func foldSender(_ address: String) -> String {
        let parts = address.lowercased().split(separator: "@", maxSplits: 1)
        guard parts.count == 2 else { return address.lowercased() }
        return parts[0] + "@" + AvatarStore.siteDomain(String(parts[1]))
    }

    /// At most one differing character per ten (edit distance), at least one.
    private static func nearlySame(_ a: String, _ b: String) -> Bool {
        let a = Array(a), b = Array(b)
        let allowed = max(1, min(a.count, b.count) / 10)
        guard abs(a.count - b.count) <= allowed, !a.isEmpty, !b.isEmpty else { return a == b }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count] <= allowed
    }

    /// Previews count a folded group as one row.
    private func visible(_ section: DateSection) -> [Entry] {
        let all = entries(section)
        return section.more.map { Array(all.prefix($0.preview)) } ?? all
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        if !section.title.isEmpty { header(section) }
                        let shown = visible(section)
                        ForEach(shown) { entry in
                            switch entry {
                            case .one(let hit): row(section, hit)
                            case .group(let key, let hits, let name):
                                GroupRow(hits: hits, name: name, terms: showMatch ? model.terms : [], open: expanded.contains(key)) {
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        if expanded.remove(key) == nil { expanded.insert(key) }
                                    }
                                } markRead: {
                                    markRead(hits.filter { !$0.meta.isRead }.map(\.id))
                                }
                                .leaving(hits.contains { leaving.contains($0.id) })
                                .id("\(section.id)/\(key)")
                                if expanded.contains(key) {
                                    ForEach(hits) { row(section, $0).padding(.leading, 16) }
                                }
                            }
                        }
                        if let more = section.more, section.count > shown.reduce(0, { $0 + $1.hits.count }) {
                            showAll(section, opens: more.opens)
                        }
                    }
                    if !showMatch { Color.clear.frame(height: 1).onAppear { model.loadMore() } }
                }
                .overlayScroller()
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .focusable(active)
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(.downArrow) { move(1, proxy) }
            .onKeyPress(.upArrow) { move(-1, proxy) }
            .onKeyPress(characters: .init(charactersIn: "jkesu#rRf")) { press in shortcut(press, proxy) }
            .onChange(of: model.query) { expanded = [] }  // a new search starts with its groups closed
        }
    }

    private func row(_ section: DateSection, _ hit: SearchHit) -> some View {
        HitRow(hit: hit, selected: model.selection == hit.id, showMatch: showMatch, terms: showMatch ? model.terms : [])
            .leaving(leaving.contains(hit.id))
            .id(rowID(section, hit))
            .onTapGesture {
                model.selection = hit.id
                focused = true
            }
            .contextMenu { menu(hit.meta) }
    }

    private func header(_ section: DateSection) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Eyebrow(section.title)
            Spacer()
            if !showMatch {
                Text(Fmt.count(section.count)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.faint)
            }
            // The unread section's rows on screen: single messages and opened groups, not closed groups or the rest.
            if section.more?.opens == .unread {
                let ids = visible(section).flatMap { entry -> [SearchHit] in
                    if case .group(let key, _, _) = entry, !expanded.contains(key) { return [] }
                    return entry.hits
                }.filter { !$0.meta.isRead }.map(\.id)
                if !ids.isEmpty { MarkAllRead(count: ids.count) { markRead(ids) } }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    /// The rows slide out first, then leave the list and the rest close up over them.
    private func markRead(_ ids: [Int64]) {
        withAnimation(.easeIn(duration: 0.2)) { leaving.formUnion(ids) }
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            model.markRead(ids)
            leaving.subtract(ids)
        }
    }

    /// Acts on the right-clicked row without opening it, which would mark it read.
    @ViewBuilder private func menu(_ meta: MessageMeta) -> some View {
        Button(L("回覆（R）", "Reply (R)")) { model.compose(.reply, on: meta.id) }
        Button(L("全部回覆（⇧R）", "Reply All (⇧R)")) { model.compose(.replyAll, on: meta.id) }
        Button(L("轉寄（F）", "Forward (F)")) { model.compose(.forward, on: meta.id) }
        Divider()
        Button(L("封存（E）", "Archive (E)")) { model.perform(.archive, on: meta.id) }
        Button(meta.isRead ? L("標為未讀（U）", "Mark as Unread (U)") : L("標為已讀（U）", "Mark as Read (U)")) { model.perform(meta.isRead ? .markUnread : .markRead, on: meta.id) }
        Button(meta.isFlagged ? L("移除旗標（S）", "Unflag (S)") : L("加旗標（S）", "Flag (S)")) { model.perform(meta.isFlagged ? .unflag : .flag, on: meta.id) }
        Button(L("標為垃圾郵件", "Mark as Junk")) { model.perform(.junk, on: meta.id) }
        Divider()
        Button(L("移到垃圾桶（#）", "Move to Trash (#)"), role: .destructive) { model.perform(.trash, on: meta.id) }
    }

    private func showAll(_ section: DateSection, opens box: BrowseBox) -> some View {
        Button { model.box = box } label: {
            HStack(spacing: 4) {
                Text(L("顯示全部 \(Fmt.count(section.count)) 封", "Show All \(Fmt.count(section.count))"))
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Gmail-style keys on the list: j/k move, e archive, # trash, s flag, u read/unread, r reply, R reply all, f forward.
    private func shortcut(_ press: KeyPress, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard press.modifiers.subtracting(.shift).isEmpty else { return .ignored }
        switch press.characters {
        case "j": return move(1, proxy)
        case "k": return move(-1, proxy)
        default: break
        }
        guard let meta = model.message?.meta, meta.id == model.selection else { return .ignored }
        switch press.characters {
        case "e": model.perform(.archive)
        case "#": model.perform(.trash)
        case "s": model.perform(meta.isFlagged ? .unflag : .flag)
        case "u": model.perform(meta.isRead ? .markUnread : .markRead)
        case "r": model.compose(.reply)
        case "R": model.compose(.replyAll)
        case "f": model.compose(.forward)
        default: return .ignored
        }
        return .handled
    }

    private func move(_ step: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        // A closed group is one stop, its newest message; landing there opens the group.
        let rows = sections.flatMap { s in
            visible(s).flatMap { e -> [(DateSection, SearchHit, String?)] in
                guard case .group(let key, let hits, _) = e else { return e.hits.map { (s, $0, nil) } }
                return expanded.contains(key) ? hits.map { (s, $0, nil) } : [(s, hits[0], key)]
            }
        }
        guard !rows.isEmpty else { return .ignored }
        let current = rows.firstIndex { $0.1.id == model.selection } ?? (step > 0 ? -1 : rows.count)
        let next = min(max(current + step, 0), rows.count - 1)
        if let key = rows[next].2 { expanded.insert(key) }
        model.selection = rows[next].1.id
        proxy.scrollTo(rowID(rows[next].0, rows[next].1))
        return .handled
    }

    /// A message moving between sections (unread dropping into 今天) is a new row, not the old one carried along
    /// mid-animation with its selection.
    private func rowID(_ section: DateSection, _ hit: SearchHit) -> String { "\(section.id)/\(hit.id)" }
}

/// Over the list while an account isn't signed in: its new mail doesn't come in.
private struct SignInNotice: View {
    let app: AppModel

    var body: some View {
        if let email = app.accountStates.filter({ $0.value == .signedOut }).keys.sorted().first {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("\(email) 還沒登入，收不到新信", "\(email) isn’t signed in, so new mail doesn’t arrive"))
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                SignInButton(app: app, email: email, label: L("用 Google 登入", "Sign In with Google"))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }
}

/// "已移到垃圾桶 · 復原" floating under the list after a message is trashed, marked as spam or sent.
private struct UndoPill: View {
    let text: String
    var done = false
    let help: String
    /// Takes it back; nil once that is no longer possible.
    let action: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            if done {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 14)).symbolRenderingMode(.palette).foregroundStyle(.white, .green)
                    .padding(.trailing, -6)
            }
            Text(text)
                .foregroundStyle(Theme.paper.opacity(0.85))
            if let action {
                Button(action: action) {
                    Text(L("復原", "Undo")).fontWeight(.semibold).foregroundStyle(Theme.paper).underline(hovering)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("z", modifiers: .command)
                .help(help)
                .onHover { hovering = $0 }
                .pointerStyle(.link)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Theme.ink, in: Capsule())
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }
}

struct Message: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 20, weight: .light))
            Text(text).font(.system(size: 13)).multilineTextAlignment(.center).textSelection(.enabled)
        }
        .foregroundStyle(Theme.muted)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HitRow: View {
    let hit: SearchHit
    let selected: Bool
    let showMatch: Bool
    var terms: [String] = []
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(hit.meta.isRead ? Color.clear : Theme.ink)
                .frame(width: 6, height: 6)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(Highlight.attributed(Fmt.sender(hit.meta), terms))
                        .font(.system(size: 13, weight: hit.meta.isRead ? .medium : .bold))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(Fmt.short(hit.meta.date))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                }
                HStack(spacing: 6) {
                    Text(hit.meta.subject.isEmpty ? AttributedString(L("（無主旨）", "(No Subject)")) : Highlight.attributed(hit.meta.subject, terms))
                        .font(.system(size: 13))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if hit.meta.isFlagged { Image(systemName: "flag.fill").font(.system(size: 10)).foregroundStyle(Theme.flag) }
                }
                HStack(alignment: .top, spacing: 6) {
                    Text(Highlight.attributed(hit.snippet, terms))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    if showMatch { MatchMark(match: hit.match) }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(selected ? Theme.selected : (hovering ? Theme.fill : .clear), in: RoundedRectangle(cornerRadius: Theme.radius))
        .overlay(alignment: .leading) {
            if selected { Capsule().fill(Theme.ink).frame(width: 3).padding(.vertical, 10) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// Mail from one sender with one subject (a bank's login notices), folded into one row that opens into the messages.
private struct GroupRow: View {
    let hits: [SearchHit]
    /// A fold rule's name, shown in place of the sender; its messages may come from several senders.
    var name: String?
    var terms: [String] = []
    let open: Bool
    let toggle: () -> Void
    let markRead: () -> Void
    @State private var hovering = false

    var body: some View {
        let newest = hits[0].meta
        let unread = hits.filter { !$0.meta.isRead }.count
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(unread > 0 ? Theme.ink : Color.clear)
                .frame(width: 6, height: 6)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(Highlight.attributed(name ?? Fmt.sender(newest), terms))
                        .font(.system(size: 13, weight: unread > 0 ? .bold : .medium))
                        .lineLimit(1)
                    Text(Fmt.count(hits.count))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 6)
                        .frame(height: 16)
                        .background(Theme.hover, in: Capsule())
                    Spacer(minLength: 6)
                    Text(Fmt.short(newest.date))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                }
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text(Highlight.attributed((name == nil ? "" : Fmt.sender(newest) + "　") + (newest.subject.isEmpty ? L("（無主旨）", "(No Subject)") : newest.subject), terms))
                        .font(.system(size: 13))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if unread > 0 { MarkAllRead(count: unread, action: markRead) }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(hovering ? Theme.fill : .clear, in: RoundedRectangle(cornerRadius: Theme.radius))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(open ? L("收起", "Collapse") : L("展開這 \(hits.count) 封", "Expand \(hits.count) messages"))
        .onTapGesture(perform: toggle)
    }
}

private extension View {
    func leaving(_ on: Bool) -> some View { offset(x: on ? -60 : 0).opacity(on ? 0 : 1) }
}

private struct MarkAllRead: View {
    let count: Int
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(L("全部已讀", "Mark All Read"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(hovering ? Theme.selected : Theme.hover, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerStyle(.link)
        .help(L("這 \(count) 封都標為已讀", count == 1 ? "Mark this message as read" : "Mark these \(count) messages as read"))
    }
}

/// How a hit was found: ● semantic, ○ keyword, ◐ both.
private struct MatchMark: View {
    let match: SearchHit.Match

    var body: some View {
        let (symbol, help): (String, String) = switch match {
        case .both: ("circle.lefthalf.filled", L("語意＋關鍵字", "Semantic + keyword"))
        case .semantic: ("circle.fill", L("語意", "Semantic"))
        case .keyword: ("circle", L("關鍵字", "Keyword"))
        }
        Image(systemName: symbol)
            .font(.system(size: 8))
            .foregroundStyle(Theme.faint)
            .padding(.top, 3)
            .help(help)
    }
}
