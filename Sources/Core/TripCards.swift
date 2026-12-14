import Foundation

enum TripCardKind: String, Codable, Sendable {
    case taxi, help
    var title: String { self == .taxi ? "打车地址卡" : "紧急求助卡" }
}

/// Only these four labels are prepared in advance. No emergency number is inferred.
struct TripCardWords {
    let ride: String
    let help: String
    let allergies: String
    let contact: String
    private init(_ ride: String, _ help: String, _ allergies: String, _ contact: String) {
        self.ride = ride
        self.help = help
        self.allergies = allergies
        self.contact = contact
    }

    static let translations: [String: Self] = [
        "zh-Hans": Self("请送我到这个地址，谢谢。", "我需要帮助，请帮帮我。", "过敏信息", "紧急联系人"),
        "en": Self("Please take me to this address. Thank you!", "I need help. Please help me.", "Allergies", "Emergency contact"),
        "ja": Self("この住所までお願いします。", "困っています。助けてください。", "アレルギー", "緊急連絡先"),
        "ko": Self("이 주소로 가 주세요. 감사합니다.", "도움이 필요합니다. 도와주세요.", "알레르기", "비상 연락처"),
        "fr": Self("À cette adresse, s’il vous plaît.", "J’ai besoin d’aide. Aidez-moi, s’il vous plaît.", "Allergies", "Contact d’urgence"),
        "de": Self("Bitte fahren Sie mich zu dieser Adresse.", "Ich brauche Hilfe. Bitte helfen Sie mir.", "Allergien", "Notfallkontakt"),
        "it": Self("Mi porti a questo indirizzo, per favore.", "Ho bisogno di aiuto. Aiutatemi, per favore.", "Allergie", "Contatto di emergenza"),
        "es": Self("Por favor, lléveme a esta dirección.", "Necesito ayuda. Por favor, ayúdeme.", "Alergias", "Contacto de emergencia"),
        "pt": Self("Por favor, leve-me a este endereço.", "Preciso de ajuda. Por favor, ajude-me.", "Alergias", "Contato de emergência"),
        "th": Self("กรุณาไปส่งฉันตามที่อยู่นี้", "ฉันต้องการความช่วยเหลือ กรุณาช่วยฉันด้วย", "ข้อมูลการแพ้", "ผู้ติดต่อฉุกเฉิน"),
        "vi": Self("Vui lòng đưa tôi đến địa chỉ này.", "Tôi cần giúp đỡ. Xin hãy giúp tôi.", "Dị ứng", "Liên hệ khẩn cấp"),
        "ms": Self("Tolong bawa saya ke alamat ini.", "Saya perlukan bantuan. Tolong bantu saya.", "Alahan", "Hubungan kecemasan"),
        "id": Self("Tolong antar saya ke alamat ini.", "Saya perlu bantuan. Tolong bantu saya.", "Alergi", "Kontak darurat"),
        "nl": Self("Breng me alstublieft naar dit adres.", "Ik heb hulp nodig. Help me alstublieft.", "Allergieën", "Contactpersoon voor noodgevallen"),
        "ar": Self("من فضلك خذني إلى هذا العنوان.", "أحتاج إلى المساعدة. ساعدني من فضلك.", "الحساسية", "جهة الاتصال في حالات الطوارئ"),
        "ru": Self("Отвезите меня по этому адресу, пожалуйста.", "Мне нужна помощь. Помогите, пожалуйста.", "Аллергии", "Контакт для экстренной связи")
    ]
    static let languages = AppLanguage.allCases.filter { translations[$0.rawValue] != nil }
}

struct TripCardDraft: Equatable, Codable, Sendable {
    let kind: TripCardKind
    var language: String
    var name = ""
    var detail = ""
    var phone = ""
    var localDetail = ""

    init(kind: TripCardKind, language: AppLanguage, itinerary: TravelCard? = nil) {
        self.kind = kind
        self.language = TripCardWords.translations[language.rawValue] == nil ? "en" : language.rawValue
        if kind == .taxi, let itinerary {
            name = itinerary.lodging
            detail = itinerary.address
        }
    }

    var valid: Bool {
        TripCardWords.translations[language] != nil && name.count <= 180 && phone.count <= 60 &&
            detail.count <= 320 && localDetail.count <= 450 && (kind == .help || phone.isEmpty) &&
            (!detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || localDetail.isEmpty)
    }

    var ready: Bool {
        guard valid else { return false }
        if kind == .help { return true } // The plain request for help works without personal data.
        return [name, detail].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    mutating func changeDetail(_ value: String) {
        if value != detail { detail = value; localDetail = "" }
    }

    mutating func choose(_ code: String) {
        guard language != code, TripCardWords.translations[code] != nil else { return }
        language = code
        localDetail = ""
    }

    // A taxi display can never inherit a phone number, booking code or dates
    // from the private itinerary. An empty allergy field makes no medical claim.
    var display: TripCardDisplay? {
        guard ready, let words = TripCardWords.translations[language] else { return nil }
        let original = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = localDetail.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        let extra = !local.isEmpty && local != original
        if kind == .taxi {
            return TripCardDisplay(heading: words.ride, title: label, value: extra ? local : original,
                                   original: extra ? original : "", contactLabel: "", contact: "", phone: "")
        }
        return TripCardDisplay(heading: words.help, title: original.isEmpty ? "" : words.allergies,
                               value: extra ? local : original, original: extra ? original : "",
                               contactLabel: label.isEmpty && number.isEmpty ? "" : words.contact,
                               contact: label, phone: number)
    }
}

struct TripCardDisplay: Equatable, Sendable {
    let heading: String
    let title: String
    let value: String
    let original: String
    let contactLabel: String
    let contact: String
    let phone: String
}
