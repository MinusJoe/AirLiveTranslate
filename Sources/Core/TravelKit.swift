import Foundation

struct TravelDestination: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let language: AppLanguage
    let currency: String
    let locale: String

    static let places: [Self] = [
        ("US", "美国", "en-US", "USD"), ("JP", "日本", "ja-JP", "JPY"),
        ("KR", "韩国", "ko-KR", "KRW"), ("GB", "英国", "en-GB", "GBP"),
        ("AU", "澳大利亚", "en-AU", "AUD"), ("CA", "加拿大", "en-CA", "CAD"),
        ("SG", "新加坡", "en-SG", "SGD"), ("HK", "中国香港", "en-HK", "HKD"),
        ("FR", "法国", "fr-FR", "EUR"), ("DE", "德国", "de-DE", "EUR"),
        ("IT", "意大利", "it-IT", "EUR"), ("ES", "西班牙", "es-ES", "EUR"),
        ("PT", "葡萄牙", "pt-PT", "EUR"), ("TH", "泰国", "th-TH", "THB"),
        ("VN", "越南", "vi-VN", "VND"), ("MY", "马来西亚", "ms-MY", "MYR"),
        ("ID", "印度尼西亚", "id-ID", "IDR"), ("BR", "巴西", "pt-BR", "BRL"),
        ("MX", "墨西哥", "es-MX", "MXN"), ("CH", "瑞士", "de-CH", "CHF"),
        ("NL", "荷兰", "nl-NL", "EUR"), ("IN", "印度", "en-IN", "INR")
    ].compactMap { (id, title, locale, currency) in
        guard let code = locale.split(separator: "-").first, let language = AppLanguage(rawValue: String(code)) else { return nil }
        return Self(id: id, title: title, language: language, currency: currency, locale: locale)
    }

    func variant(for selected: AppLanguage, available: [SpeechVariant]) -> SpeechVariant? {
        let matches = available.filter { $0.language == selected }
        if let region = matches.first(where: { $0.matches(locale) }) { return region }
        return matches.first(where: { $0 == .defaultVariant(for: selected) }) ?? matches.first
    }
}

struct TravelPhrase: Identifiable, Codable, Equatable, Sendable {
    let chinese: String
    let foreign: String
    var id: String { chinese }

    static let sources = [
        "我想办理入住", "房费包含早餐吗？", "请问最晚几点退房？", "押金是多少？",
        "请到这个地址。", "行李在哪里领取？", "我来取车", "在哪里还车",
        "请问可以刷卡吗？", "请帮我叫一辆出租车。", "请慢一点说。", "请把数字写下来。"
    ]

    static func bundled(for language: AppLanguage) -> [TravelPhrase] {
        let phrases: [String]
        switch language {
        case .chinese: phrases = sources
        case .english:
            phrases = ["I'd like to check in.", "Is breakfast included in the rate?", "What time is check-out?",
                       "How much is the deposit?", "Please take me to this address.", "Where can I collect my luggage?",
                       "I'm here to pick up my rental car.", "Where do I return the car?", "Can I pay by card?",
                       "Could you call a taxi for me?", "Could you speak more slowly?", "Could you write the number down?"]
        case .japanese:
            phrases = ["チェックインをお願いします。", "朝食は料金に含まれていますか？", "チェックアウトは何時までですか？",
                       "デポジットはいくらですか？", "この住所までお願いします。", "手荷物の受け取りはどこですか？",
                       "レンタカーを受け取りに来ました。", "車はどこに返却すればいいですか？", "カードで払えますか？",
                       "タクシーを呼んでいただけますか？", "もう少しゆっくり話してください。", "数字を書いていただけますか？"]
        case .korean:
            phrases = ["체크인하려고 왔습니다.", "숙박 요금에 조식이 포함되어 있나요?", "체크아웃은 몇 시까지인가요?",
                       "보증금은 얼마인가요?", "이 주소로 가 주세요.", "수하물은 어디에서 찾나요?",
                       "렌터카를 인수하러 왔습니다.", "차는 어디에 반납하면 되나요?", "카드로 결제할 수 있나요?",
                       "택시를 불러 주시겠어요?", "조금만 천천히 말씀해 주세요.", "숫자를 적어 주시겠어요?"]
        default: return []
        }
        return zip(sources, phrases).map { Self(chinese: $0, foreign: $1) }
    }
}

/// Only explicit fields are offered for review. Do not save an imported
/// booking document, booking references, payment details or identity numbers.
struct TravelCard: Codable, Equatable, Sendable {
    var lodging = ""
    var address = ""
    var flight = ""
    var checkIn = ""
    var checkOut = ""
    var isEmpty: Bool { [lodging, address, flight, checkIn, checkOut].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    var valid: Bool { [lodging, address, flight, checkIn, checkOut].allSatisfy { $0.count <= 180 && $0.utf8.count <= 1000 } }

    static func extract(from text: String) -> Self {
        var card = Self()
        let fields: [(WritableKeyPath<TravelCard, String>, String)] = [
            (\.address, "(?:酒店)?地址|(?:hotel )?address|住所|주소"),
            (\.lodging, "酒店(?:名[称稱]?)?|饭店|旅馆|住宿|hotel(?: name)?|property(?: name)?|ホテル名|숙소"),
            (\.flight, "航班(?:号|號)?|flight(?: number| no\\.?)?|便名|항공편"),
            (\.checkIn, "入住(?:日期|时间)?|check[ -]?in(?: date| time)?|arrival date|チェックイン|체크인"),
            (\.checkOut, "退房(?:日期|时间)?|check[ -]?out(?: date| time)?|departure date|チェックアウト|체크아웃")
        ]
        let compiled = fields.compactMap { field, name -> (WritableKeyPath<Self, String>, NSRegularExpression)? in
            guard let regex = try? NSRegularExpression(pattern: "(?i)^(?:" + name + ")[\\s:：#-]+(.+)$") else { return nil }
            return (field, regex)
        }
        for line in text.prefix(60_000).split(whereSeparator: \.isNewline).prefix(800) {
            let raw = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard raw.count <= 240, !raw.contains("@"),
                  raw.range(of: #"(?i)passport|confirmation|secret|payment|booking|reservation|password|credit|reserved by|\b(?:pin|pnr|keypad|lockbox)\b|(?:access|door|entry|check[ -]?in)\s*code|门禁码|入住码|护照|身份证|密码|订单号|确认码|银行卡|预订号|(?:\d[ -]*){12,}"#, options: .regularExpression) == nil else { continue }
            for (field, regex) in compiled where card[keyPath: field].isEmpty {
                guard let hit = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
                      let span = Range(hit.range(at: 1), in: raw) else { continue }
                let value = raw[span].trimmingCharacters(in: .whitespacesAndNewlines)
                guard value.count <= 180 else { continue }
                if field == \TravelCard.flight {
                    guard let code = value.range(of: #"(?i)^[A-Z0-9]{2,3}\s?\d{1,4}[A-Z]?(?![A-Z0-9])"#,
                                                 options: .regularExpression),
                          value[code].contains(where: \.isLetter) else { continue }
                    card.flight = String(value[code]).uppercased()
                } else {
                    if field == \TravelCard.lodging,
                       raw.range(of: #"(?i)^(?:hotel|property|住宿|酒店)\s+(?!name\b|[:：#-])"#, options: .regularExpression) != nil { continue }
                    if field == \TravelCard.checkIn || field == \TravelCard.checkOut {
                        guard value.range(of: #"(?i)\d{1,4}\s*[-./:：年月日时点]\s*\d{0,2}|\d+\s*[ap]m\b|\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b"#,
                                          options: .regularExpression) != nil else { continue }
                    }
                    card[keyPath: field] = value
                }
                break
            }
        }
        return card
    }
}
