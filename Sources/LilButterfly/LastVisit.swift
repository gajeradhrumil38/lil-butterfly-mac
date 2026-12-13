import AppKit

/// How a roaming visit looked and flew, so it can be shown again the same way.
struct RoamingMotion: Equatable {
    let edge: ScreenEdge
    let rest: CGPoint
    let assetIndex: Int
    let companionAssetIndex: Int?
    /// How it arrived, how it held position, how it left, and the small
    /// butterfly that came along (if any) with its own flights.
    var arrival = FlightStyle.swoop
    var arrivalSeed: UInt64 = 1
    var hover = HoverStyle.circle
    var exit = FlightStyle.swoop
    var exitSeed: UInt64 = 1
    var littleOneAssetIndex: Int?
    var littleArrivalSeed: UInt64 = 1
    var littleExitSeed: UInt64 = 1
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
    /// nil: the dice decide; true: always bring the little one (previews).
    var littleOne: Bool?
    var celebrates = false
    var screenIndex: Int?
    var roaming: RoamingMotion?
    var docked: DockedMotion?
}
