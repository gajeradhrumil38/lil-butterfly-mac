import AppKit

/// How a roaming visit looked and flew, so it can be shown again the same way.
struct RoamingMotion: Equatable {
    let edge: ScreenEdge
    let rest: CGPoint
    let assetIndex: Int
    let companionAssetIndex: Int?
}

/// The same for a docked visit. `venture` is where the butterfly flew to
/// deliver the message, or nil when it stayed parked.
struct DockedMotion: Equatable {
    let venture: CGPoint?
    let assetIndex: Int
}

/// The most recent visit, kept in memory for the menu's "Show Last Again".
struct LastVisit {
    var message: String
    var checkIn: CheckInContent?
    var restingSeconds: Double
    var displayWidth: CGFloat
    var withCompanion = false
    var celebrates = false
    var screenIndex: Int?
    var roaming: RoamingMotion?
    var docked: DockedMotion?
}
