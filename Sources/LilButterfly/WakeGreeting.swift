import Foundation

/// Decides when opening the lid or waking the Mac deserves a "welcome back".
struct WakeGreeting {
    static let minimumAway: TimeInterval = 30 * 60
    static let minimumGap: TimeInterval = 3 * 60 * 60
    /// Time to unlock and settle in before anything appears.
    static let settleDelay: TimeInterval = 60

    static let messages = [
        "Welcome back 🦋",
        "Good to see you again",
        "Back at it — gently does it",
        "Hello again. Water first?",
    ]

    private(set) var asleepSince: Date?
    private var lastGreeting: Date?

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

    func shouldGreet(after away: TimeInterval, at date: Date = Date()) -> Bool {
        guard away >= Self.minimumAway else { return false }
        guard let lastGreeting else { return true }
        return date.timeIntervalSince(lastGreeting) >= Self.minimumGap
    }

    mutating func markGreeted(at date: Date = Date()) { lastGreeting = date }
}
