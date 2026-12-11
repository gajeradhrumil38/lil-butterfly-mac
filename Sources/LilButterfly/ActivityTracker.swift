import AppKit

/// Turns "when should a visit actually show something specific" from pure
/// randomness into a couple of real-world signals — the same basic idea
/// break-reminder apps like Stretchly/Time Out/Awareness use: system-wide
/// idle time via CGEventSourceSecondsSinceLastEventType, which needs no
/// Accessibility permission since it only reads an aggregate idle-seconds
/// counter, never individual keystrokes or clicks.
final class ActivityTracker {

    /// Below this many idle seconds, the user counts as "still here" for
    /// firing a scheduled visit — long enough not to misfire during a
    /// normal pause between keystrokes, short enough to actually skip an
    /// empty desk.
    static let idleThreshold: TimeInterval = 45

    /// An idle stretch at least this long counts as a break already
    /// taken — the continuous-use clock resets rather than treating a
    /// 10-minute coffee run as part of the same unbroken session.
    private static let sessionResetIdleThreshold: TimeInterval = 180

    private static let pollInterval: TimeInterval = 20

    /// How much real continuous screen time triggers the eye-rest
    /// check-in (which still paces the actual break as 20 seconds, per
    /// the 20-20-20 rule — only the "every 20 minutes" cadence is
    /// overridden here, to a gentler default that fires far less often).
    static let eyeRestInterval: TimeInterval = 2 * 60 * 60

    /// A much longer uninterrupted stretch gets its own, stronger nudge
    /// (Breathe With Me) once per stretch, rather than repeating every
    /// time the interval is crossed again.
    static let longSessionThreshold: TimeInterval = 3 * 60 * 60

    /// Blink Break is a different, much lower-friction ask than the full
    /// eye-rest reset (a few seconds, no 20-second hold), so it can afford
    /// a shorter, independent cadence rather than sharing eyeRestInterval
    /// — screens measurably cut blink rate the whole time you're looking
    /// at one, not just every two hours.
    static let blinkBreakInterval: TimeInterval = 40 * 60

    /// The eye-rest cadence tightens as an unbroken session drags on —
    /// eyes that have been on screen for four hours need a break more
    /// often than ones twenty minutes into the day. A real break (3+
    /// minutes idle) resets continuousActiveSeconds, so this relaxes back
    /// to the gentle default on its own.
    var currentEyeRestInterval: TimeInterval {
        switch continuousActiveSeconds {
        case ..<(3 * 3600): return Self.eyeRestInterval        // 2h
        case ..<(5 * 3600): return 60 * 60                     // 1h
        default: return 40 * 60                                // 40m
        }
    }

    private(set) var continuousActiveSeconds: TimeInterval = 0
    private(set) var secondsSinceLastEyeRestPrompt: TimeInterval = 0
    private(set) var secondsSinceLastBlinkBreak: TimeInterval = 0
    private(set) var hasShownLongSessionNudgeThisSession = false
    private var timer: Timer?
    private var lastTick: Date?

    /// kCGAnyInputEventType — "the most recent event of any input type".
    /// Swift's `.null` is NOT this (it's event type 0, which never occurs
    /// and reports ~time-since-boot, ~24h on a normal day) — passing it
    /// made isIdle permanently true, so scheduled visits were deferred
    /// forever and the activity clocks never advanced.
    static let anyInputEventType = CGEventType(rawValue: ~0)!

    var idleSeconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Self.anyInputEventType)
    }

    var isIdle: Bool { idleSeconds >= Self.idleThreshold }

    func start() {
        timer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func tick(now: Date = Date(), idle: TimeInterval? = nil) {
        let idle = idle ?? idleSeconds
        // Timers don't run while the Mac sleeps, and the keypress that wakes
        // it makes `idle` small again, so a long gap between ticks is the
        // only sign that the user was away.
        let gap = lastTick.map { now.timeIntervalSince($0) } ?? 0
        lastTick = now
        if max(idle, gap) >= Self.sessionResetIdleThreshold {
            continuousActiveSeconds = 0
            secondsSinceLastEyeRestPrompt = 0
            secondsSinceLastBlinkBreak = 0
            hasShownLongSessionNudgeThisSession = false
        } else if idle < Self.idleThreshold {
            continuousActiveSeconds += Self.pollInterval
            secondsSinceLastEyeRestPrompt += Self.pollInterval
            secondsSinceLastBlinkBreak += Self.pollInterval
        }
        // Between idleThreshold and sessionResetIdleThreshold — a short
        // pause, e.g. reading something — neither adds to nor resets
        // either clock.
    }

    func markEyeRestShown() { secondsSinceLastEyeRestPrompt = 0 }
    func markBlinkBreakShown() { secondsSinceLastBlinkBreak = 0 }
    func markLongSessionNudgeShown() { hasShownLongSessionNudgeThisSession = true }
}
