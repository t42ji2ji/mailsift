import Foundation

/// Decides what a message is for from its sender and subject. The order in `category` matters: sign-in mail is told
/// apart before anything else, and a sender known for one kind of mail outranks what a subject happens to mention.
/// Only general words and widely used services belong here; what is particular to one mailbox goes in a custom category.
enum CategoryRules {
    /// Bump when the rules change; all mail is then labelled again.
    static let version = "2"

    /// Codes, sign-ins, passwords and account security.
    static let security = Pattern(#"驗證|認證碼|確認碼|一次性|登入|登錄|密碼|通行密鑰|異常活動|安全性(快訊|警示|通知)|verification|verify|sign[- ]?in\b|signed in|log[- ]?in\b|logged in|one[- ]time (code|pass)|(confirmation|security|login) code|passcode|password|passkey|two[- ]factor|2fa|security (alert|key|notice)|suspicious|confirm your (e-?mail|account)|magic link|(authentication|recovery|access) code|\bis your (\w+ )?code\b|\byour (?!discount|promo|coupon|referral|invit|gift|voucher|source|claude|vs)\w+ code\b|^your code\b|\bcode is\b|new device|device authori[sz]ation|新(裝置|設備|设备|装置)|(設備|裝置|设备|装置)(進行)?(授權|授权|登录)|(帳戶|帳號)安全|安全資訊|验证(码|你|您|邮箱|电子)|登录(异常|提醒|通知|验证)|(重置|重设|修改|登录)密码|確認你的電子郵件|確認您的電子郵件"#)
    private static let policy = Pattern(#"服務條款|隱私權|terms of (service|use)|privacy (policy|notice|statement)|(update|change)s? to .{0,40}(terms|policy|policies|agreement)"#)
    private static let bill = Pattern(#"收據|發票|帳單|賬單|月結單|對帳單|\breceipts?\b|\binvoices?\b|billing statement|account statement|領収書|payment (failed|to|received|unsuccessful|declined|confirm|method)|refund"#)
    private static let payment = Pattern(#"付款|支付|扣款|繳費|繳款|收費|轉帳|轉賬|匯款|匯入|入帳|到帳|到賬|消費|刷卡|交易|存款|存入|提領|提款|提幣|存幣|儲值|入金|出金|帳務|退款|退貨|強平|訂單|訂購|預訂|訂餐|購買|出貨|到貨|取貨|寄件|配送|送達|包裹|訂位|訂房|機票|電子票|訂票|購票|取票|車票|行程|委託|成交|\bpayments?\b|\borders?\b|\bpurchase|(has|been|order|items?) shipped|shipping|shipment|out for delivery|delivered|delivery|\bpackage\b|\bbooking|reservation|itinerary|e-?ticket|your tickets?|subscription|renewal|withdraw|deposit|transaction|charged|payout|\btrip\b|ご予約|ご注文"#)
    private static let promotion = Pattern(#"\d+ ?% ?(off|折)|[\d.一二三四五六七八九兩]+ ?折|優惠|折扣|特價|折價券|限時|免運|加碼|抽獎|大獎|獎勵|好康|好禮|禮物|贈品|[禮贈]券|開卡禮|折 ?\$ ?\d|(現金|點數|最高|刷卡|消費).{0,6}回饋|回饋.{0,6}\d|滿額|滿千|早鳥|現折|現省|雙(10|11|12)|(?<!for )\bsale\b|coupon|promo code|discount|black friday|cyber monday|last (chance|call)|early bird|limited[- ]time|ends (tonight|today|soon)|days? left|save (up to|\d|\$|big)|special offer|exclusive offer|free (trial|month)|webinar|研討會|<ad>|\[ad\]|[\[(【（]廣告|新品|新商品|上架|開賣|下殺|獨享|贈送|送您|搶先"#)
    private static let work = Pattern(#"^((re|fwd?|回覆|轉寄)[:：] *)*(邀請[:：]|更新邀請函|加上附註的更新邀請函|已取消的活動|已更新的邀請|已接受|已拒絕|暫定|invitation:|updated invitation|accepted:|declined:|tentative|cancell?ed( event)?:|記錄[:：]|notes:)|會議|\bmeeting|面試|\binterview|(?<!永續)合約(?!網格)|docusign|已完成[:：]|shared .{1,80} with you|與(您|你)(共用|分享)|commented on|mentioned you|assigned (to )?you|指派給"#)
    private static let development = Pattern(#"\bbuild\b.{0,30}(failed|succeeded|complete)|\bdeploy|pull request|^(re: )?\[[\w.-]+/[\w.-]+\]|testflight|app store connect|app review|is now available to test|completed processing|\bapi\b|\bsdk\b|repositor|\bcrash|\bgithub\b|\boauth\b|\bwebhook|開發者|developer|\bpipeline\b|% of budget"#)
    private static let newsletter = Pattern(#"newsletter|\bdigest\b|weekly|週報|周報|電子報|日報|早报|月報|\bdaily\b|\bmonthly\b|\bissue #?\d|\bvol\.? ?\d|^#\d+|\bepisode\b|精選"#)
    private static let notice = Pattern(#"條款|隱私|政策|協議更新|通知|提醒|公告|\bterms\b|privacy|\bpolicy\b|reminder|\bnotice|notification|action required|到期|儲存空間|storage|expir|welcome|歡迎|activat|your .{0,20}account|帳戶|帳號|註冊|important|unread|未讀|訊息|update to"#)

    static let reply = Pattern(#"^(re|回覆)[:：]"#)

    private static let developerSender = Pattern(#"[@.](github|gitlab|getsentry|sentry|vercel|netlify|railway|heroku|supabase|npmjs|docker|jetbrains|gitbook|digitalocean|stackoverflow|postman|snyk|codesandbox|gitpod|circleci|rapidapi|flutterflow|widgetbook|shorebird|codemagic|localizely|appradar|clerk|render|cursor|replit|lovable|expo|huggingface)\.(com|io|dev|app|co)$|[@.]fly\.io$|gdg\.community\.dev$|^(testflight|developer|appreview|googledevelopers|cloudplatform|googleplay|firebase|no-reply-googleplay)"#)
    private static let newsletterSender = Pattern(#"[@.](substack|medium|redditmail|quora|beehiiv)\.com$|[@.]ghost\.io$|[@.]daily\.dev$|[@.]creator\.patreon|^(newsletters?|digest|weekly|daily|editor|letters|informer|postmaster)[-_+.@]|[-_+.](newsletters?|digest)@"#)
    private static let promotionSender = Pattern(#"[@.](edm|mailhunter|promo|offers?|deals|marketing|emarketing|enews|newsletter)\.|edm\.com|^(edm|enews|marketing|promo(tions?)?|offers?|deals|affiliate)[-_+.@]"#)
    private static let paymentSender = Pattern(#"^(billing|invoices?|receipts?|payments?|statements?|ebill\w*|e-?invoice|orders?|failed-payments|reservation|booking|shipping)[-_+.@]|^\w*payments-noreply|[@.](ebill|einvoice|estatement|myestatement)"#)
    private static let socialSender = Pattern(#"[@.](facebookmail|instagram|linkedin|twitter|x|discord|discordapp|pinterest|meetup|luma|luma-mail)\.com$|[@.]threads\.net$"#)
    private static let workSender = Pattern(#"[@.](asana|slack|miro|trello)\.com$|[@.]atlassian\.net$|[@.]mail\.notion\.(so|com)$|[@.]docusign\.net$|[@.]linear\.app$|[@.]zoom\.us$|^(calendar-notification|gemini-notes)@google"#)
    private static let noticeSender = Pattern(#"^(security|accounts?(-security)?|alerts?|notice|privacy|legal)[-_+.@]|@accounts?\.|accountprotection|[@.]legal\."#)

    /// The category the message itself points to; nil when neither its sender nor its subject says.
    /// `sender` is a lowercased address.
    static func category(sender: String, subject: String) -> MailCategory? {
        if security.matches(subject) || policy.matches(subject) { return .notifications }
        let selling = promotion.matches(subject)
        let fromNewsletter = newsletterSender.matches(sender)
        if !selling, !fromNewsletter, bill.matches(subject) { return .transactions }
        if developerSender.matches(sender) { return selling ? .promo : .dev }
        if fromNewsletter { return selling ? .promo : .newsletter }
        if workSender.matches(sender) || work.matches(subject) { return .work }
        if selling || promotionSender.matches(sender) { return .promo }
        if payment.matches(subject) || paymentSender.matches(sender) { return .transactions }
        if socialSender.matches(sender) { return .notifications }
        if development.matches(subject) { return .dev }
        if newsletter.matches(subject) { return .newsletter }
        if noticeSender.matches(sender) || notice.matches(subject) { return .notifications }
        return nil
    }

    /// A custom category's words, any one of which puts a message in it when found in the sender or subject.
    static func words(_ description: String) -> [String] {
        description.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Matches any of a custom category's words. A Latin word has to stand on its own, so "exam" misses "example.com".
    static func pattern(_ words: [String]) -> Pattern? {
        guard !words.isEmpty else { return nil }
        return Pattern(words.map { word in
            let latin = { (c: Character?) in c.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false }
            return (latin(word.first) ? "(?<![a-z0-9])" : "") + NSRegularExpression.escapedPattern(for: word) + (latin(word.last) ? "(?![a-z0-9])" : "")
        }.joined(separator: "|"))
    }

    struct Pattern: @unchecked Sendable {  // NSRegularExpression is immutable and thread-safe
        private let regex: NSRegularExpression
        init(_ pattern: String) { regex = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive) }
        func matches(_ text: String) -> Bool { regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
    }
}
