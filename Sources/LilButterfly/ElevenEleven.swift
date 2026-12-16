import Foundation

/// The 11:11 wish: offered in that one minute, morning and night, and only
/// to someone who is there. A missed one is simply missed.
enum ElevenEleven {
    static func isNow(_ date: Date, calendar: Calendar = .current) -> Bool {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return (time.hour == 11 || time.hour == 23) && time.minute == 11
    }

    static func isDue(now: Date, lastShown: Date?, calendar: Calendar = .current) -> Bool {
        guard isNow(now, calendar: calendar) else { return false }
        return lastShown.map { now.timeIntervalSince($0) > 60 * 60 } ?? true
    }

    /// The two minutes before, and the minute itself: a regular reminder
    /// waits, so it is not sitting on screen when 11:11 arrives.
    static func isClose(_ date: Date, calendar: Calendar = .current) -> Bool {
        (0...2).contains { isNow(date.addingTimeInterval(Double($0) * 60), calendar: calendar) }
    }
}
