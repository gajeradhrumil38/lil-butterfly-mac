import Foundation

/// Decides what opening the lid or waking the Mac deserves: a quick smile
/// right after unlocking, and, rarely, a "welcome back" card a little later.
struct WakeGreeting {
    /// The smile: after a short break, at most every 15 minutes.
    static let smileMinimumAway: TimeInterval = 2 * 60
    static let smileMinimumGap: TimeInterval = 15 * 60
    /// The card: after a real break, at most every 3 hours.
    static let minimumAway: TimeInterval = 30 * 60
    static let minimumGap: TimeInterval = 3 * 60 * 60
    /// Time back at the keyboard, after unlocking, before the card.
    static let settleDelay: TimeInterval = 45

    static let messages = [
        "Welcome back 🦋",
        "Good to see you again",
        "Back at it — gently does it",
        "Hello again. Water first?",
    ]

    /// Wordings that fit the time of day and how long the break was.
    static func pool(away: TimeInterval, hour: Int) -> [String] {
        var lines = messages
        switch hour {
        case 5..<12: lines += ["Good morning 🌅", "Morning. Water first? 💧"]
        case 18..<24: lines += ["Good evening 🦋", "Evening. Take it easy tonight"]
        default: break
        }
        if away >= 90 * 60 {
            let hours = Int((away / 3600).rounded())
            lines.append("Back after \(hours) hours — water first?")
            lines.append("It's been \(hours) hours. Good to see you 🦋")
        }
        return lines
    }

    /// The quick hello on opening the lid. Always a greeting plus a name or
    /// title, so it feels personal and never the same every time.
    static let smilePool = [
        "Hi 🦋", "Hi Kavii 🦋", "Hi Founder 🦋", "Hi Nanu Baby 🦋",
        "Hey Kavii 💛", "Hello Founder ✨", "Hi Nanu Baby 💛", "Kavii! 🦋",
    ]

    static func smile(last: String? = nil) -> String {
        smilePool.filter { $0 != last }.randomElement()!
    }

    static func message(away: TimeInterval, now: Date = Date(), calendar: Calendar = .current) -> String {
        pool(away: away, hour: calendar.component(.hour, from: now)).randomElement()!
    }

    private(set) var asleepSince: Date?
    private var lastGreeting: Date?
    private var lastSmile: Date?

    /// Lid, display and system sleep all report; the earliest one counts.
    mutating func sleep(at date: Date = Date()) {
        if asleepSince == nil { asleepSince = date }
    }

    /// How long the user was away, or nil if this wake was already handled.
    mutating func wake(at date: Date = Date()) -> TimeInterval? {
        guard let since = asleepSince else { return nil }
        asleepSince = nil
        return date.timeIntervalSince(since)
    }

    func shouldSmile(after away: TimeInterval, at date: Date = Date()) -> Bool {
        guard away >= Self.smileMinimumAway else { return false }
        guard let lastSmile else { return true }
        return date.timeIntervalSince(lastSmile) >= Self.smileMinimumGap
    }

    mutating func markSmiled(at date: Date = Date()) { lastSmile = date }

    func shouldGreet(after away: TimeInterval, at date: Date = Date()) -> Bool {
        guard away >= Self.minimumAway else { return false }
        guard let lastGreeting else { return true }
        return date.timeIntervalSince(lastGreeting) >= Self.minimumGap
    }

    mutating func markGreeted(at date: Date = Date()) { lastGreeting = date }
}

/// Waits until the Mac is really ready to be looked at (screen on, not at the
/// lock screen) by asking, once a second, instead of trusting the order in
/// which lock and wake notifications arrive.
enum ReadinessWait {
    static func run(
        isReady: @escaping () -> Bool,
        isStillWanted: @escaping () -> Bool,
        maxTries: Int = 600,
        schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        },
        then: @escaping () -> Void
    ) {
        guard isStillWanted() else { return }
        if isReady() { then(); return }
        guard maxTries > 0 else { return }
        schedule(1) {
            run(isReady: isReady, isStillWanted: isStillWanted, maxTries: maxTries - 1, schedule: schedule, then: then)
        }
    }
}
