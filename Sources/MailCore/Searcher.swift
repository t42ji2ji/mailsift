import Foundation
import NaturalLanguage

/// Keyword search over subject, sender and body, with the text around the first word found.
struct Searcher {
    let store: IndexStore

    func search(_ query: String, filter: SearchFilter, limit: Int) throws -> [SearchHit] {
        let groups = SearchTerms.groups(query)
        guard !groups.isEmpty else { return [] }
        let terms = groups.flatMap { $0 }
        let ids = try store.keywordSearch(groups, filter: filter, limit: limit)
        let rows = try store.metaAndBody(ids)
        return ids.compactMap { id in
            rows[id].map { SearchHit(meta: $0.meta, snippet: Self.snippet($0.body, terms: terms)) }
        }
    }

    /// `text` with web and mailto links blanked out: in mail converted from HTML they are about a third of the text.
    static func withoutLinks(_ text: String) -> String {
        text.replacingOccurrences(of: #"<?\b(https?://|mailto:)[^\s>]*>?"#, with: " ", options: .regularExpression)
    }

    /// Text around the first occurrence of any term, else the start of the body. Links are left out.
    static func snippet(_ body: String, terms: [String], length: Int = 160) -> String {
        let text = withoutLinks(body).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let hit = terms.lazy.compactMap { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) }
            .min { $0.lowerBound < $1.lowerBound }
        guard let hit else { return String(text.prefix(length)) }
        let start = text.index(hit.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let snippet = String(text[start...].prefix(length))
        return start == text.startIndex ? snippet : "…" + snippet
    }
}

/// The words of a query, for keyword search and highlighting. Spaces separate words; text in Chinese or Japanese is
/// segmented further. The segmenter splits words it doesn't know into characters (訂位 → 訂 位), so runs of single
/// characters are joined back. Particles and short English function words are dropped when other words remain.
/// Common Chinese mail words also look for their English forms, since much of the mail they describe (bills, orders,
/// bookings) arrives in English.
public enum SearchTerms {
    /// Words of the same meaning in mail, Chinese and English. A Chinese word also looks for the other words of its
    /// row; an English word looks for the Chinese ones (its English neighbors are often wider: "receipt" is not a
    /// "statement"). English entries match as substrings, so a stem covers its forms ("verif": verify, verification).
    private static let pairs: [(zh: [String], en: [String])] = [
        // Money
        (["帳單", "賬單", "月結單"], ["bill", "statement", "invoice", "receipt"]),
        (["發票"], ["invoice"]),
        (["收據"], ["receipt"]),
        (["付款", "繳費", "繳款", "扣款"], ["payment", "paid"]),
        (["退款"], ["refund"]),
        (["轉帳", "匯款"], ["transfer", "remittance"]),
        (["交易"], ["transaction"]),
        (["信用卡"], ["credit card"]),
        (["薪資", "薪水"], ["salary", "payroll", "payslip"]),
        (["報稅", "稅單", "所得稅"], ["tax"]),
        (["保險", "保單"], ["insurance"]),
        (["捐款"], ["donation"]),
        (["報價"], ["quote", "quotation"]),
        // Shopping
        (["訂單", "訂購", "購買"], ["order", "purchase"]),
        (["出貨", "寄出"], ["shipped", "shipping", "dispatched"]),
        (["包裹", "物流", "配送", "到貨"], ["package", "parcel", "deliver"]),
        (["退貨"], ["return"]),
        (["優惠", "折扣"], ["discount", "promo", "coupon", "sale"]),
        (["會員"], ["membership", "member"]),
        (["點數", "紅利"], ["points", "rewards"]),
        // Subscriptions and accounts
        (["訂閱"], ["subscription", "subscribe"]),
        (["續訂", "續約"], ["renew"]),
        (["取消", "退訂"], ["cancel", "unsubscribe"]),
        (["到期", "過期"], ["expir"]),
        (["密碼"], ["password"]),
        (["重設"], ["reset"]),
        (["驗證碼", "驗證"], ["verif", "one-time code"]),
        (["登入"], ["sign in", "sign-in", "login", "log in"]),
        (["帳號", "帳戶"], ["account"]),
        (["安全", "異常"], ["security", "suspicious", "unusual"]),
        (["歡迎"], ["welcome"]),
        (["確認"], ["confirm"]),
        (["提醒"], ["reminder"]),
        // Travel
        (["機票", "航班"], ["flight"]),
        (["登機"], ["boarding"]),
        (["行程"], ["itinerary", "trip"]),
        (["訂位", "預訂", "訂房"], ["booking", "reservation"]),
        (["飯店", "住宿"], ["hotel", "accommodation"]),
        // Work
        (["會議"], ["meeting"]),
        (["邀請"], ["invitation", "invite"]),
        (["面試"], ["interview"]),
        (["履歷"], ["resume"]),
        (["錄取"], ["offer letter"]),
        (["職缺", "工作機會"], ["job", "position"]),
        (["合約", "合同"], ["contract", "agreement"]),
        (["簽署"], ["signature", "e-sign"]),
        (["報告"], ["report"]),
        (["申請"], ["application"]),
        (["活動"], ["event"]),
        (["報名"], ["registration", "register"]),
        (["課程"], ["course"]),
        (["證書", "憑證"], ["certificate"]),
        // Life
        (["預約", "掛號"], ["appointment"]),
        (["健康檢查", "健檢"], ["health check", "checkup"]),
        (["電子報"], ["newsletter"]),
        (["更新"], ["update"]),
    ]

    private static let translations: [String: [String]] = {
        var map: [String: [String]] = [:]
        for (zh, en) in pairs {
            for word in zh { map[word, default: []] += zh.filter { $0 != word } + en }
            for word in en { map[word, default: []] += zh }
        }
        return map.mapValues { words in
            var seen = Set<String>()
            return words.filter { seen.insert($0).inserted }
        }
    }()

    /// Each word of the query with the words of the same meaning, if any.
    public static func groups(_ query: String) -> [[String]] {
        of(query).map { [$0] + (translations[$0.lowercased()] ?? []) }
    }

    /// The words of the query and the words of the same meaning, for highlighting.
    public static func all(_ query: String) -> [String] {
        groups(query).flatMap { $0 }
    }

    private static let fillers: Set<String> = [
        "的", "了", "在", "是", "和", "與", "及", "或", "跟", "把", "被", "嗎", "呢", "吧", "a", "an", "the", "to", "for",
        "of", "in", "on", "at", "and", "or", "with", "from", "by", "is", "my", "me", "i",
    ]

    public static func of(_ query: String) -> [String] {
        var terms: [String] = []
        for word in query.split(whereSeparator: \.isWhitespace).map(String.init) {
            guard word.unicodeScalars.contains(where: isCJK) else { terms.append(word); continue }
            let before = terms.count
            var run = ""
            func flush() { if !run.isEmpty { terms.append(run); run = "" } }
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = word
            tokenizer.enumerateTokens(in: word.startIndex..<word.endIndex) { range, _ in
                let token = String(word[range])
                if fillers.contains(token) {
                    flush()
                } else if token.count == 1, token.unicodeScalars.allSatisfy(isCJK) {
                    run += token
                } else {
                    flush()
                    terms.append(token)
                }
                return true
            }
            flush()
            if terms.count == before { terms.append(word) }
            // The segmenter splits some mail words (驗證碼 → 驗證 碼, 電子報 → 電子 報); join them back.
            var i = before
            while i < terms.count {
                if let n = (2...3).reversed().first(where: { i + $0 <= terms.count && translations[terms[i..<i + $0].joined()] != nil }) {
                    terms.replaceSubrange(i..<i + n, with: [terms[i..<i + n].joined()])
                }
                i += 1
            }
        }
        var seen = Set<String>()
        terms = terms.filter { seen.insert($0.lowercased()).inserted }
        let kept = terms.filter { !fillers.contains($0.lowercased()) && !($0.count == 1 && $0.unicodeScalars.allSatisfy(isCJK)) }
        return kept.isEmpty ? terms : kept
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: true
        default: false
        }
    }
}
