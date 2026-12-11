import Foundation

/// When a main update's card is due. A card can be missed, so it comes back a
/// day later while the update is still not installed, and stops after three.
struct UpdateReminder: Codable, Equatable {
    static let maxShows = 3
    static let gap: TimeInterval = 24 * 60 * 60

    /// The release series ("1.4") the counts below belong to.
    var series: String?
    var shows = 0
    var lastShown = Date.distantPast

    func isDue(for series: String, now: Date = Date()) -> Bool {
        guard series == self.series else { return true }
        return shows < Self.maxShows && now.timeIntervalSince(lastShown) >= Self.gap
    }

    mutating func markShown(_ series: String, now: Date = Date()) {
        if series != self.series { self = UpdateReminder(series: series) }
        shows += 1
        lastShown = now
    }
}
