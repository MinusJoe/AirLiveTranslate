import Foundation

struct TravelShare: Equatable, Codable, Sendable {
    let payer: String
    let people: [String]

    static func names(_ raw: String) -> [String] {
        var seen = Set<String>()
        return raw.components(separatedBy: CharacterSet(charactersIn: ",，、\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    var valid: Bool {
        (2...30).contains(people.count) && people.contains(payer)
            && people.allSatisfy { $0.count <= 32 } && Self.names(people.joined(separator: ",")) == people
    }
}

struct TripSettlement {
    struct Transfer: Equatable {
        let from: String
        let to: String
        let value: Decimal
    }
    let currency: String
    let count: Int
    var transfers: [Transfer] = []

    // Keep the original currency when an expense has no frozen exchange rate.
    static func groups(_ entries: [TripExpense], target: String) -> [Self] {
        let shared = entries.filter { $0.valid && $0.sharing?.valid == true }
        let groups = Dictionary(grouping: shared) { $0.cost(in: target) == nil ? $0.currency : target }
        return groups.keys.sorted().map { Self(entries: groups[$0] ?? [], currency: $0) }
    }

    private init(entries: [TripExpense], currency: String) {
        self.currency = currency
        count = entries.count
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        // Some Foundation implementations report a generic maximumFractionDigits.
        // Use the actual number of places displayed for this currency.
        let rendered = formatter.string(from: 0) ?? "0.00"
        let digits = rendered.split(separator: ".").dropFirst().first?.prefix(while: { $0.isNumber }).count ?? 0
        let scale = NSDecimalNumber(mantissa: 1, exponent: Int16(digits), isNegative: false).decimalValue
        var balances: [String: Decimal] = [:]
        for entry in entries {
            guard let split = entry.sharing, let cost = entry.cost(in: currency) else { continue }
            var raw = cost * scale, total: Decimal = 0, part: Decimal = 0
            NSDecimalRound(&total, &raw, 0, .plain)
            var quotient = total / Decimal(split.people.count)
            NSDecimalRound(&part, &quotient, 0, .down)
            let remainder = total - part * Decimal(split.people.count)
            balances[split.payer, default: 0] += total
            for (index, name) in split.people.sorted().enumerated() {
                balances[name, default: 0] -= part + (Decimal(index) < remainder ? 1 : 0)
            }
        }
        let names = balances.keys.sorted()
        var creditors = names.filter { balances[$0, default: 0] > 0 }
        for name in names {
            while balances[name, default: 0] < 0, let payee = creditors.last {
                let amount = min(-balances[name, default: 0], balances[payee, default: 0])
                transfers.append(.init(from: name, to: payee, value: amount / scale))
                balances[name, default: 0] += amount
                balances[payee, default: 0] -= amount
                if balances[payee] == 0 { creditors.removeLast() }
            }
        }
    }
}

struct TaxEstimate {
    let included: Decimal
    let refund: Decimal
    let net: Decimal
    init?(price: Decimal, rate: Decimal, share: Decimal, fee: Decimal) {
        guard price > 0, rate > 0, rate <= 100, (0...100).contains(share), fee >= 0 else { return nil }
        included = price * rate / (100 + rate)
        refund = max(0, included * share / 100 - fee)
        net = price - refund
    }
}
