import Foundation

enum CaptionSize {
    static let key = "captions.pointSize"
    static let standard = 14
    static let range = 13...30

    static func prepare(in defaults: UserDefaults = .standard) {
        if defaults.object(forKey: key) != nil {
            let saved = defaults.integer(forKey: key)
            let bounded = min(range.upperBound, max(range.lowerBound, saved))
            if saved != bounded { defaults.set(bounded, forKey: key) }
        } else if defaults.bool(forKey: "captions.largeText") {
            defaults.set(22, forKey: key)
        }
    }
}
