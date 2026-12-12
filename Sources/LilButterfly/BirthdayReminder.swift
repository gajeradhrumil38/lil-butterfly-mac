import Foundation

/// A countdown to the birthday (September 3rd, fixed). It shows up now and
/// then, not daily: the nearer the day, the more often.
enum BirthdayReminder {
    static let month = 9
    static let day = 3

    /// The next September 3rd on or after today.
    static func nextBirthday(from now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        let year = calendar.component(.year, from: today)
        for candidateYear in [year, year + 1] {
            if let date = calendar.date(from: DateComponents(year: candidateYear, month: month, day: day)), date >= today {
                return date
            }
        }
        return today
    }

    static func countdown(from now: Date, calendar: Calendar = .current) -> (months: Int, days: Int) {
        let today = calendar.startOfDay(for: now)
        let parts = calendar.dateComponents([.month, .day], from: today, to: nextBirthday(from: now, calendar: calendar))
        return (parts.month ?? 0, parts.day ?? 0)
    }

    static func daysUntil(from now: Date, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: nextBirthday(from: now, calendar: calendar)).day ?? 0
    }

    /// Minimum days between two reminders.
    static func gapDays(daysUntil: Int) -> Int {
        switch daysUntil {
        case ..<8: return 1
        case ..<31: return 3
        case ..<91: return 7
        default: return 14
        }
    }

    /// `roll` is a random 0..<1: once the gap has passed, any one visit
    /// carries the reminder about one time in six. The day itself is
    /// certain, once.
    static func isDue(now: Date, lastShown: Date?, roll: Double, calendar: Calendar = .current) -> Bool {
        let left = daysUntil(from: now, calendar: calendar)
        let sinceLast = lastShown.flatMap {
            calendar.dateComponents([.day], from: calendar.startOfDay(for: $0), to: calendar.startOfDay(for: now)).day
        }
        if left == 0 { return (sinceLast ?? 1) >= 1 }
        if let sinceLast, sinceLast < gapDays(daysUntil: left) { return false }
        return roll < 1.0 / 6.0
    }

    /// "8 months, 23 days", "12 days", "1 month".
    static func span(from now: Date, calendar: Calendar = .current) -> String {
        let left = countdown(from: now, calendar: calendar)
        func plural(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }
        if left.months == 0 { return plural(left.days, "day") }
        if left.days == 0 { return plural(left.months, "month") }
        return "\(plural(left.months, "month")), \(plural(left.days, "day"))"
    }

    static func message(now: Date, calendar: Calendar = .current, variant: Int = Int.random(in: 0..<3)) -> String {
        let total = daysUntil(from: now, calendar: calendar)
        if total == 0 { return "Happy birthday! 🎂 Hope today is gentle and sweet 🎉" }
        if total == 1 { return "Tomorrow is your birthday! 🎂" }
        let span = span(from: now, calendar: calendar)
        switch variant {
        case 0: return "Hey! \(span) until your birthday 🎂"
        case 1: return "\(span) to go until your birthday — cake time 🎂"
        default: return "Hey, just \(span) until September 3rd 🎂"
        }
    }

    enum Kind: String, CaseIterable {
        case countdown, wish, gift

        var title: String {
            switch self {
            case .countdown: return "Countdown"
            case .wish: return "Make a Wish"
            case .gift: return "Pick a Gift"
            }
        }
    }

    /// Far from the day it is mostly the quiet countdown; closer in, the
    /// interactive cards join in; on the day itself it is always the wish.
    static func pickKind(now: Date, roll: Double, calendar: Calendar = .current) -> Kind {
        let left = daysUntil(from: now, calendar: calendar)
        if left == 0 { return .wish }
        if left <= 30 { return roll < 0.34 ? .countdown : (roll < 0.67 ? .wish : .gift) }
        return roll < 0.7 ? .countdown : (roll < 0.85 ? .wish : .gift)
    }
}
