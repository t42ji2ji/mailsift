import MailCore
import Observation
import SwiftUI

@MainActor @Observable
final class TrashModel {
    private(set) var items: [MessageMeta] = []
    private(set) var loading = false
    var selection = Set<Int64>()
    private(set) var preview: ParsedMessage?
    private(set) var restoring: Int?
    var result: String?

    /// .trash, .spam or .drafts: unindexed mailboxes.
    let role: MailboxRole
    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private var previewTask: Task<Void, Never>?

    init(app: AppModel, role: MailboxRole) {
        self.app = app
        self.role = role
    }

    /// Changes when mail does, so the list follows drafts saved and mail moved elsewhere.
    var revision: Int { app.indexRevision }

    var title: String { role == .spam ? L("垃圾郵件", "Junk") : role == .drafts ? L("草稿", "Drafts") : L("垃圾桶", "Trash") }
    /// Both move the mail back to the inbox.
    var restoreLabel: String { role == .spam ? L("不是垃圾郵件", "Not Junk") : L("還原", "Restore") }

    func reload() {
        guard let lib = app.library else { return }
        loading = true
        Task {
            let role = role
            items = await Task.detached { lib.mailbox(role) }.value
            let ids = Set(items.map(\.id))
            selection = selection.filter { ids.contains($0) }
            loading = false
        }
    }

    /// Previews the single selected message (trashed mail isn't indexed, so it is parsed from its file).
    func selectionChanged() {
        previewTask?.cancel()
        preview = nil
        guard selection.count == 1, let meta = items.first(where: { $0.id == selection.first }), let lib = app.library else { return }
        previewTask = Task {
            if let source = app.source, !source.isDownloaded(meta.id) { try? await source.download(meta.id) }
            let parsed = await Task.detached { try? lib.source.parse(meta) }.value
            guard !Task.isCancelled else { return }
            preview = parsed
        }
    }

    func openDraft() {
        guard let id = selection.first else { return }
        result = nil
        Task {
            do { try await app.openDraft(id) } catch { result = SearchModel.describe(error) }
        }
    }

    func restore() {
        guard let lib = app.library, !selection.isEmpty else { return }
        let ids = Array(selection)
        restoring = ids.count
        result = nil
        Task {
            do {
                let r = try await lib.perform(.restore, ids: ids)
                result = r.failed.isEmpty
                    ? L("已移回收件匣 \(Fmt.count(r.succeeded.count)) 封", "Moved \(Fmt.count(r.succeeded.count)) to Inbox")
                    : L("已移回收件匣 \(Fmt.count(r.succeeded.count)) 封 · 失敗 \(Fmt.count(r.failed.count)) 封", "Moved \(Fmt.count(r.succeeded.count)) to Inbox · \(Fmt.count(r.failed.count)) failed")
            } catch {
                result = SearchModel.describe(error)
            }
            restoring = nil
            selection = []
            reload()
            app.resync()  // restored mail returns to the index
        }
    }

    /// Trash only: deletes the selection for good.
    func deletePermanently() {
        guard let lib = app.library, !selection.isEmpty else { return }
        let ids = Array(selection)
        restoring = ids.count
        result = nil
        Task {
            do {
                let r = try await lib.perform(.deletePermanently, ids: ids)
                result = r.failed.isEmpty
                    ? L("已永久刪除 \(Fmt.count(r.succeeded.count)) 封", "Deleted \(Fmt.count(r.succeeded.count)) permanently")
                    : L("已永久刪除 \(Fmt.count(r.succeeded.count)) 封 · 失敗 \(Fmt.count(r.failed.count)) 封", "Deleted \(Fmt.count(r.succeeded.count)) permanently · \(Fmt.count(r.failed.count)) failed")
            } catch {
                result = SearchModel.describe(error)
            }
            restoring = nil
            selection = []
            reload()
        }
    }
}

struct TrashView: View {
    @Bindable var model: TrashModel
    @State private var confirmingDelete = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                list
            }
            .frame(minWidth: 320, idealWidth: 420, maxWidth: 520)
            .background(Theme.paper)
            Rectangle().fill(Theme.hairline).frame(width: 1)
            preview
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)
        }
        .task(id: model.revision) { model.reload() }
        .onChange(of: model.selection) { model.selectionChanged() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.title).font(.system(size: 26, weight: .semibold)).tracking(-0.4)
                Text(Fmt.count(model.items.count)).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.muted)
            }
            if model.role == .drafts {
                Button(L("繼續寫", "Continue Writing")) { model.openDraft() }
                    .buttonStyle(InkButtonStyle())
                    .disabled(model.selection.count != 1)
                if let r = model.result { Text(r).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(2) }
            } else { actions }
        }
        .padding(.horizontal, 22)
        .padding(.top, 44)
        .confirmationDialog(L("永久刪除 \(Fmt.count(model.selection.count)) 封郵件？", model.selection.count == 1 ? "Permanently delete 1 message?" : "Permanently delete \(Fmt.count(model.selection.count)) messages?"), isPresented: $confirmingDelete) {
            Button(L("永久刪除", "Delete Permanently"), role: .destructive) { model.deletePermanently() }
        } message: {
            Text(L("刪除後無法復原。", "You can’t undo this action."))
        }
        .padding(.bottom, 12)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button(model.selection.isEmpty ? model.restoreLabel : L("\(model.restoreLabel) · \(Fmt.count(model.selection.count)) 封", "\(model.restoreLabel) · \(Fmt.count(model.selection.count))")) { model.restore() }
                .buttonStyle(InkButtonStyle())
                .disabled(model.selection.isEmpty || model.restoring != nil)
            if model.role == .trash {
                Button(L("永久刪除", "Delete Permanently")) { confirmingDelete = true }
                    .buttonStyle(LineButtonStyle())
                    .disabled(model.selection.isEmpty || model.restoring != nil)
            }
            if model.restoring != nil { ProgressView().controlSize(.mini) }
            if let r = model.result { Text(r).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(2) }
        }
    }

    @ViewBuilder private var list: some View {
        if model.items.isEmpty {
            Message(symbol: model.role == .spam ? "xmark.bin" : model.role == .drafts ? "doc.text" : "trash", text: model.loading ? L("讀取中", "Loading") : L("\(model.title)是空的", "\(model.title) Is Empty"))
        } else {
            List(model.items, selection: $model.selection) { meta in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(Fmt.sender(meta)).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Spacer()
                        Text(Fmt.short(meta.date)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                    Text(meta.subject.isEmpty ? L("（無主旨）", "(No Subject)") : meta.subject).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                .padding(.vertical, 3)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder private var preview: some View {
        if let m = model.preview {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(m.meta.subject.isEmpty ? L("（無主旨）", "(No Subject)") : m.meta.subject)
                        .font(.system(size: 20, weight: .semibold))
                    Text("\(Fmt.sender(m.meta)) · \(Fmt.date.string(from: m.meta.date)) · \(m.meta.mailbox.account)")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    Text(Linkify.attributed(m.bodyText)).font(.system(size: 14)).lineSpacing(5).textSelection(.enabled)
                }
                .overlayScroller()
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.top, 44)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity)
            }
        } else if model.selection.count > 1 {
            Message(symbol: "square.stack", text: L("已選 \(Fmt.count(model.selection.count)) 封", model.selection.count == 1 ? "1 Message Selected" : "\(Fmt.count(model.selection.count)) Messages Selected"))
        } else {
            Image(systemName: "trash").font(.system(size: 28, weight: .ultraLight)).foregroundStyle(Theme.faint)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
