import Foundation

/// A countdown to the birthday (September 3rd, fixed). It shows up once a
/// day, each time with a different line.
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

    /// "8 months, 23 days", "12 days", "1 month".
    static func span(from now: Date, calendar: Calendar = .current) -> String {
        let left = countdown(from: now, calendar: calendar)
        func plural(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }
        if left.months == 0 { return plural(left.days, "day") }
        if left.days == 0 { return plural(left.months, "month") }
        return "\(plural(left.months, "month")), \(plural(left.days, "day"))"
    }

    /// Twenty ways to say how long is left. `{span}` is "8 months, 23 days".
    static let headlines = [
        "Hey! {span} until your birthday",
        "{span} to go until your birthday",
        "Psst… your birthday is {span} away",
        "Only {span} until your special day",
        "Counting down: {span} to your birthday",
        "{span} and it's your birthday",
        "Guess what? {span} until your birthday",
        "Your birthday is {span} away",
        "Hello you! {span} until your birthday",
        "Just {span} until September 3rd",
        "Mark the calendar: {span} to your birthday",
        "{span} until the cake comes out",
        "Little reminder: your birthday is in {span}",
        "Getting closer… {span} to your birthday",
        "Your day is coming: {span} to go",
        "Hey you, {span} until you turn a year brighter",
        "{span} until the best day of the year",
        "The countdown is on: {span} until your birthday",
        "Soon! {span} until your birthday",
        "Hi there, your birthday is only {span} away",
    ]

    private static let trailers = ["🎂", "🎉", "🎈", "🍰", "✨"]

    static func headline(now: Date, variant: Int, calendar: Calendar = .current) -> String {
        headlines[((variant % headlines.count) + headlines.count) % headlines.count]
            .replacingOccurrences(of: "{span}", with: span(from: now, calendar: calendar))
    }

    static func message(now: Date, calendar: Calendar = .current, variant: Int = Int.random(in: 0..<20)) -> String {
        let total = daysUntil(from: now, calendar: calendar)
        if total == 0 { return "Happy birthday! 🎂 Hope today is gentle and sweet 🎉" }
        if total == 1 { return "Tomorrow is your birthday! 🎂" }
        return headline(now: now, variant: variant, calendar: calendar) + " " + trailers[variant % trailers.count]
    }

    /// Walks all twenty in a shuffled order, then reshuffles and goes round
    /// again, never opening a new round with the line that just closed one.
    struct VariantCycle: Codable, Equatable {
        var order: [Int] = []
        var next = 0

        mutating func take(count: Int = BirthdayReminder.headlines.count) -> Int {
            if order.count != count || next >= order.count {
                let last = order.last
                var fresh = Array(0..<count).shuffled()
                if fresh.count > 1, fresh.first == last { fresh.swapAt(0, fresh.count - 1) }
                order = fresh
                next = 0
            }
            defer { next += 1 }
            return order[next]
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

/// Decides when today's one birthday reminder is due: after a random amount
/// of real, at-the-screen time (1 to 20 minutes), re-rolled every day. The
/// progress is saved, so a restart or an update does not lose it and several
/// short sessions add up. On the birthday itself it is due after two minutes.
struct BirthdayPacer: Codable, Equatable {
    private var day: Date?
    private var presentSeconds: TimeInterval = 0
    private var threshold: TimeInterval = 0

    static let onTheDaySeconds: TimeInterval = 120
    /// A new day starts at 5 AM: midnight in the middle of a late session
    /// used to allow a second card minutes after the first.
    static let dayStartHour = 5
    /// And never two cards closer than this, even across 5 AM.
    static let minimumGap: TimeInterval = 8 * 60 * 60
    /// Reading or watching counts: no input for this long still means here.
    static let presentIdleLimit: TimeInterval = 3 * 60

    static func day(of date: Date, calendar: Calendar) -> Date {
        calendar.startOfDay(for: calendar.date(byAdding: .hour, value: -dayStartHour, to: date) ?? date)
    }

    static func randomThreshold() -> TimeInterval { .random(in: 60...3 * 60) }

    /// Call once per tick. `present` is whether someone is really there to
    /// see a card; only those ticks count. True when the reminder is due.
    mutating func tick(now: Date, present: Bool, elapsed: TimeInterval, lastShownAt: Date?, onTheDay: Bool = false,
                       calendar: Calendar = .current, rollThreshold: () -> TimeInterval = BirthdayPacer.randomThreshold) -> Bool {
        let today = Self.day(of: now, calendar: calendar)
        if day != today {
            day = today
            presentSeconds = 0
            threshold = rollThreshold()
        }
        if let lastShownAt, Self.day(of: lastShownAt, calendar: calendar) == today
            || now.timeIntervalSince(lastShownAt) < Self.minimumGap { return false }
        guard present else { return false }
        presentSeconds += elapsed
        return presentSeconds >= (onTheDay ? min(threshold, Self.onTheDaySeconds) : threshold)
    }

    private static let key = "birthdayPacer"

    static func load() -> BirthdayPacer {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(BirthdayPacer.self, from: $0) } ?? BirthdayPacer()
    }

    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}
