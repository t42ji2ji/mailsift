import Foundation

/// What a message is for, found by rules on its sender and subject (`CategoryRules`); 關係 and part of 工作 come from
/// who the user knows. Built-in categories can be reordered and hidden; custom ones (a name and words to look for)
/// also edited and removed.
public struct MailCategory: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public var name: String
    /// Custom: words separated by commas, any of which in the sender or subject puts mail here. Built-in: what it holds.
    public var description: String
    /// Hidden from the chips; mail is still labelled with it.
    public var hidden = false

    public init(id: String, name: String, description: String, hidden: Bool = false) {
        self.id = id; self.name = name; self.description = description; self.hidden = hidden
    }

    /// A new custom category.
    public init(name: String, description: String) {
        self.init(id: "custom-" + UUID().uuidString.lowercased(), name: name, description: description)
    }

    public var isBuiltIn: Bool { Self.builtIn.contains { $0.id == id } }

    public static let work = MailCategory(id: "work", name: "工作", description: "Colleagues, meetings, shared documents, contracts")
    /// Mail from people the user writes to.
    public static let people = MailCategory(id: "people", name: "關係", description: "People the user has written to")
    public static let transactions = MailCategory(id: "transactions", name: "交易", description: "Bills, receipts, payments, orders, shipping, bookings")
    public static let notifications = MailCategory(id: "notifications", name: "通知", description: "Sign-ins, codes, account and policy notices, social updates")
    public static let dev = MailCategory(id: "dev", name: "開發", description: "Code hosting, builds, deploys, app stores, cloud services")
    public static let newsletter = MailCategory(id: "newsletter", name: "電子報", description: "Newsletters, articles, digests")
    public static let promo = MailCategory(id: "promo", name: "促銷", description: "Offers, discounts, product marketing, webinars")
    /// Mail no rule places; stored but not offered as a chip.
    public static let other = MailCategory(id: "other", name: "其他", description: "")

    /// The default categories, in the default order.
    public static let builtIn = [work, people, transactions, notifications, dev, newsletter, promo]

    /// The saved list made whole: built-ins keep their code-defined name and description but the saved place and
    /// visibility; built-ins missing from the save are appended.
    static func merged(_ saved: [MailCategory]) -> [MailCategory] {
        var result: [MailCategory] = saved.compactMap { c in
            guard let def = builtIn.first(where: { $0.id == c.id }) else { return c.id.hasPrefix("custom-") ? c : nil }
            var b = def
            b.hidden = c.hidden
            return b
        }
        result += builtIn.filter { b in !result.contains { $0.id == b.id } }
        return result
    }
}

extension MailLibrary {
    /// The categories in display order, hidden ones included.
    public func categories() -> [MailCategory] {
        MailCategory.merged((try? store.categoryDefinitions()) ?? [])
    }

    /// Saves order, visibility and custom categories. Mail is relabelled on the next sync when the words of a custom
    /// category changed.
    public func saveCategories(_ categories: [MailCategory]) throws {
        try store.setCategoryDefinitions(MailCategory.merged(categories))
    }

    /// Messages per category id in `box`.
    public func categoryCounts(_ box: BrowseBox, accounts: [String]? = nil) -> [String: Int] {
        (try? store.categoryCounts(box, accounts: accounts)) ?? [:]
    }

    /// Newest mail of a sender that decides its usual category.
    static let senderHistory = 200

    /// Labels mail that has no category yet; all of it again when the rules, the custom categories or the accounts changed.
    func labelMail() throws {
        let custom = categories().filter { !$0.isBuiltIn }
        let accounts = try store.accounts()
        let signature = ([CategoryRules.version] + accounts.sorted() + custom.map { $0.id + ":" + $0.description }).joined(separator: "\n")
        let all = try store.setting("categorySignature") != signature
        let mail = try store.mailToLabel(all: all)
        if !mail.isEmpty { try store.setCategories(categorize(mail, custom: custom, accounts: accounts), replacingAll: all) }
        if all { try store.setSetting("categorySignature", signature) }
    }

    /// Category id per message.
    func categorize(_ mail: [MailToLabel], custom: [MailCategory], accounts: Set<String>) throws -> [Int64: String] {
        let customWords = custom.compactMap { c in CategoryRules.pattern(CategoryRules.words(c.description)).map { (c.id, $0) } }
        let correspondents = (try? source.correspondents()) ?? []
        let workDomains = Set(accounts.compactMap(Self.domain)).subtracting(Self.publicDomains)

        var labels: [Int64: String] = [:]
        var unclear: [MailToLabel] = []
        for m in mail {
            if let hit = customWords.first(where: { $0.1.matches(m.senderName + " " + m.sender + "\n" + m.subject) }) {
                labels[m.id] = hit.0
                continue
            }
            let person = !Self.isAutomated(m.sender)
            if person, let d = Self.domain(m.sender), workDomains.contains(d) {
                labels[m.id] = MailCategory.work.id
                continue
            }
            let found = CategoryRules.category(sender: m.sender, subject: m.subject)
            if accounts.contains(m.sender) || (person && correspondents.contains(m.sender)) {
                labels[m.id] = found == .work ? MailCategory.work.id : MailCategory.people.id
            } else if let found {
                labels[m.id] = found.id
            } else {
                unclear.append(m)
            }
        }
        // Mail that says nothing itself takes its sender's usual category; without one, a mailing list is a newsletter.
        let signals = (try? source.signals(unclear.map(\.id))) ?? [:]
        for (sender, unclear) in Dictionary(grouping: unclear, by: \.sender) {
            let usual = try usualCategory(sender)
            for m in unclear {
                let list = signals[m.id]?.isList == true && !CategoryRules.reply.matches(m.subject)
                labels[m.id] = usual ?? (list ? MailCategory.newsletter.id : MailCategory.other.id)
            }
        }
        return labels
    }

    /// The category most of a sender's mail points to, when enough of it agrees.
    private func usualCategory(_ sender: String) throws -> String? {
        var votes: [String: Int] = [:]
        for subject in try store.subjects(from: sender, limit: Self.senderHistory) {
            if let c = CategoryRules.category(sender: sender, subject: subject) { votes[c.id, default: 0] += 1 }
        }
        guard let top = votes.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), top.value >= 3,
              Double(top.value) >= 0.6 * Double(votes.values.reduce(0, +)) else { return nil }
        return top.key
    }

    static let publicDomains: Set<String> = [
        "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com", "outlook.com", "hotmail.com", "live.com",
        "yahoo.com", "yahoo.com.tw", "proton.me", "protonmail.com",
    ]

    static func domain(_ address: String) -> String? {
        address.split(separator: "@").last.map { $0.lowercased() }
    }

    /// Addresses machines send from (no-reply, notifications, newsletters…), not people.
    public static func isAutomated(_ address: String) -> Bool {
        let local = address.split(separator: "@").first.map(String.init) ?? address
        return local.range(of: #"no[-_]?reply|do[-_]?not[-_]?reply|notif|mailer|news|bounce|^(info|support|service|updates?|hello|team|marketing|alerts?|billing|receipts?|account|security)$"#,
                           options: .regularExpression) != nil
    }
}
