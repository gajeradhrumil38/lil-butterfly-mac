import AppKit

enum ScreenEdge: String, CaseIterable {
    case left, right, top, bottom

    /// `topSafeInset` is `NSScreen.safeAreaInsets.top` — 0 on every Mac
    /// without a camera notch, and the notch's own depth on the models
    /// that have one. The overlay window is sized to the screen's full
    /// `frame` (so it can still reach right up to a non-notched screen's
    /// physical top edge), which means nothing stops a `.top` rest point
    /// from landing in the notch's cutout on the machines that have one —
    /// pixels drawn there simply aren't visible, so the message/butterfly
    /// silently loses however much of itself overlapped it. Folding this
    /// into the margin keeps every model's normal behavior (0 inset does
    /// nothing) while guaranteeing the notch is always cleared on the ones
    /// that need it.
    func restPoint(in screenFrame: CGRect, margin: CGFloat, topSafeInset: CGFloat = 0) -> CGPoint {
        let w = screenFrame.width
        let h = screenFrame.height
        switch self {
        case .left:
            return CGPoint(x: margin + CGFloat.random(in: 0...40), y: h * CGFloat.random(in: 0.2...0.8))
        case .right:
            return CGPoint(x: w - margin - CGFloat.random(in: 0...40), y: h * CGFloat.random(in: 0.2...0.8))
        case .top:
            return CGPoint(x: w * CGFloat.random(in: 0.2...0.8), y: h - margin - topSafeInset - CGFloat.random(in: 0...30))
        case .bottom:
            return CGPoint(x: w * CGFloat.random(in: 0.2...0.8), y: margin + CGFloat.random(in: 0...30))
        }
    }

    func offscreenPoint(in screenFrame: CGRect, restX: CGFloat, restY: CGFloat, margin: CGFloat) -> CGPoint {
        let w = screenFrame.width
        let h = screenFrame.height
        switch self {
        case .left: return CGPoint(x: -40, y: restY)
        case .right: return CGPoint(x: w + 40, y: restY)
        case .top: return CGPoint(x: restX, y: h + 40)
        case .bottom: return CGPoint(x: restX, y: -40)
        }
    }
}

/// Owns one transparent overlay window covering a single NSScreen, and knows
/// how to run one full "visit": fly in from an edge, show a message, wait,
/// fly back out, and clean up.
final class ScreenOverlay {

    private let window: OverlayWindow
    private let screenFrame: CGRect
    private let topSafeInset: CGFloat
    private var isBusy = false
    /// Bumped by stop() so a pending flight completion from the old visit
    /// can't create windows after the overlay has been torn down.
    private var visitID = 0
    private var closeWindow: BubbleCloseWindow?
    private var shieldWindow: CardShieldWindow?
    // NSPanel rather than ChoiceButtonWindow: the energy slider's single
    // continuous drag surface is an EnergySliderWindow, not a row of
    // ChoiceButtonWindows, and this array holds whichever kind a given
    // visit is actually showing.
    private var choiceWindows: [NSPanel] = []

    init(screen: NSScreen) {
        self.window = OverlayWindow(screen: screen)
        self.screenFrame = CGRect(origin: .zero, size: screen.frame.size)
        self.topSafeInset = screen.safeAreaInsets.top
    }

    var isAvailable: Bool { !isBusy }

    func stop() {
        visitID += 1
        isBusy = false
        closeWindow?.orderOut(nil)
        closeWindow = nil
        shieldWindow?.orderOut(nil)
        shieldWindow = nil
        choiceWindows.forEach { $0.orderOut(nil) }
        choiceWindows.removeAll()
        window.contentView?.subviews.forEach {
            $0.layer?.removeAllAnimations()
            $0.removeFromSuperview()
        }
        window.orderOut(nil)
    }

    /// Returns how the visit flew, or nil if this screen is busy. Pass a
    /// previous `motion` to fly the same way again; `recordsAnswer` is off
    /// for a repeat so one check-in is never logged twice.
    @discardableResult
    func visit(
        message: String,
        pinnedAssetIndex: Int? = nil,
        displayWidth: CGFloat = ButterflySize.widths[ButterflySize.defaultIndex],
        restingSeconds: Double = 5.0,
        actionTitle: String? = nil,
        onTapped: (() -> Void)? = nil,
        checkIn: CheckInContent? = nil,
        withCompanion: Bool = false,
        littleOne: Bool? = nil,
        motion: RoamingMotion? = nil,
        recordsAnswer: Bool = true,
        celebrates: Bool = false
    ) -> RoamingMotion? {
        guard !isBusy, let host = window.contentView else { return nil }
        isBusy = true
        visitID += 1
        let currentVisitID = visitID

        let edge = motion?.edge ?? ScreenEdge.allCases.randomElement()!
        let margin: CGFloat = 60
        let rest = motion?.rest ?? edge.restPoint(in: screenFrame, margin: margin, topSafeInset: topSafeInset)
        let off = edge.offscreenPoint(in: screenFrame, restX: rest.x, restY: rest.y, margin: margin)

        // How this visit flies: kept in the returned motion, so it can be
        // flown exactly the same way again.
        let arrival = motion?.arrival ?? FlightStyle.allCases.randomElement()!
        let arrivalSeed = motion?.arrivalSeed ?? UInt64.random(in: 1...UInt64.max)
        let hover = motion?.hover ?? HoverStyle.allCases.randomElement()!
        let exit = motion?.exit ?? FlightStyle.allCases.randomElement()!
        let exitSeed = motion?.exitSeed ?? UInt64.random(in: 1...UInt64.max)
        let littleArrivalSeed = motion?.littleArrivalSeed ?? UInt64.random(in: 1...UInt64.max)
        let littleExitSeed = motion?.littleExitSeed ?? UInt64.random(in: 1...UInt64.max)
        let wantsLittleOne = !withCompanion && (motion.map { $0.littleOneAssetIndex != nil } ?? (littleOne ?? (Double.random(in: 0..<1) < 0.25)))

        let butterfly = ButterflyView(center: off, pinnedAssetIndex: motion?.assetIndex ?? pinnedAssetIndex, displayWidth: displayWidth)
        host.addSubview(butterfly)

        // The rare "a friend came along" visit: a second, purely decorative
        // butterfly that arrives and leaves alongside the first — no
        // message, no interaction of its own, offset a little from the
        // primary's rest spot so they read as a pair rather than
        // overlapping. Slightly smaller so it doesn't compete visually
        // with the one actually delivering the message.
        let companionRest = CGPoint(x: rest.x + 30, y: rest.y + 24)
        var companion: ButterflyView?
        var companionOff: CGPoint = .zero
        if withCompanion {
            companionOff = edge.offscreenPoint(in: screenFrame, restX: companionRest.x, restY: companionRest.y, margin: margin)
            let view = ButterflyView(center: companionOff, pinnedAssetIndex: motion?.companionAssetIndex, displayWidth: displayWidth * 0.85)
            host.addSubview(view)
            companion = view
        }

        // The little one: a small butterfly that follows the big one in,
        // flits around it while it rests, and follows it out.
        var little: ButterflyView?
        var littleOff: CGPoint = .zero
        var littleRest: CGPoint = .zero
        if wantsLittleOne {
            let lift = displayWidth * 0.8 + 8
            let up: CGFloat = rest.y + lift < screenFrame.height - topSafeInset - 70 ? 1 : -1
            littleRest = CGPoint(x: rest.x + 8, y: rest.y + up * lift)
            littleOff = edge.offscreenPoint(in: screenFrame, restX: littleRest.x, restY: littleRest.y, margin: margin)
            let view = ButterflyView(center: littleOff, pinnedAssetIndex: motion?.littleOneAssetIndex, displayWidth: max(displayWidth * 0.4, 16))
            view.flapScale = 1.5
            host.addSubview(view)
            little = view
        }

        let choiceLabels: [String]
        if let actionTitle {
            choiceLabels = [actionTitle]
        } else if let checkIn {
            // The slider and the zero-tap styles all reserve one
            // full-width strip rather than one slot per choice.
            choiceLabels = checkIn.style.needsSingleReservedStrip ? [""] : checkIn.choices.map { $0.label }
        } else {
            choiceLabels = []
        }
        let bubble = BubbleView(message: message, choiceLabels: choiceLabels, checkInStyle: checkIn?.style, illustration: celebrates ? .kind(.cake) : .automatic, alternateTexts: checkIn?.possibleTexts ?? [], celebrates: celebrates)
        host.addSubview(bubble)

        func bubbleLocalRectOnScreen(_ local: CGRect) -> CGRect {
            let targetInWindow = host.convert(
                CGPoint(x: bubble.frame.minX + local.minX, y: bubble.frame.minY + local.minY),
                to: nil
            )
            let targetOnScreen = window.convertPoint(toScreen: targetInWindow)
            return CGRect(origin: targetOnScreen, size: local.size)
        }
        func closeTargetFrameOnScreen() -> CGRect { bubbleLocalRectOnScreen(bubble.closeTargetFrame) }
        // Inside the same rounded-rect card, reserved by BubbleView's own
        // layout whenever it's built with one or more choiceLabels — not a
        // separate floating pill below it.
        func choiceFrameOnScreen(_ index: Int) -> CGRect { bubbleLocalRectOnScreen(bubble.choiceFrame(at: index)) }

        func positionBubble(near point: CGPoint) {
            let onRightHalf = point.x > screenFrame.width / 2
            let x = onRightHalf
                ? point.x - butterfly.frame.width / 2 - bubble.frame.width - 10
                : point.x + butterfly.frame.width / 2 + 10
            let y = BubbleView.clampedY(point.y - bubble.frame.height / 2 + 10, height: bubble.frame.height, screenHeight: screenFrame.height, topSafeInset: topSafeInset)
            bubble.setFrameOrigin(CGPoint(x: x, y: y))

            if let closeWindow = self.closeWindow {
                closeWindow.setFrame(closeTargetFrameOnScreen(), display: true)
            }
            for (index, window) in self.choiceWindows.enumerated() {
                window.setFrame(choiceFrameOnScreen(index), display: true)
            }
        }
        positionBubble(near: off)

        // Shared by the resting timer and the close (x) button, so clicking
        // close ends the visit the same way the timer would — the message
        // disappears, then the butterfly flies off — just early. The guard
        // means whichever fires first wins; the other becomes a no-op.
        var didLeave = false
        // Set once Update Now is tapped: the card then stays up showing
        // progress until the app relaunches, instead of timing out.
        var holdOpen = false
        var updateObservers: [NSObjectProtocol] = []
        func leaveNow() {
            guard !didLeave, self.visitID == currentVisitID else { return }
            didLeave = true
            updateObservers.forEach { NotificationCenter.default.removeObserver($0) }
            butterfly.stopHover()
            companion?.stopHover()
            little?.stopHover()
            // Idempotent safety net: if the breathing style is closed
            // early (the corner x, mid-breath), this guarantees the
            // flutter rate it slowed down is always restored.
            butterfly.setFlutterRate(1.0)
            // Fade the chips/close mark alongside the card itself, not
            // after it finishes — otherwise they sit at full opacity with
            // no card behind them for the whole fade, then pop away all at
            // once once bubble.fadeOut's completion runs.
            closeWindow?.fadeOutAndOrderOut(duration: BubbleView.fadeOutDuration)
            choiceWindows.forEach { $0.fadeOutAndOrderOut(duration: BubbleView.fadeOutDuration) }
            bubble.fadeOut {
                self.closeWindow = nil
                self.shieldWindow?.orderOut(nil)
                self.shieldWindow = nil
                self.choiceWindows.removeAll()
                bubble.removeFromSuperview()
                // With a wish aboard it goes up and off the top.
                let goal = butterfly.carriesWish ? CGPoint(x: butterfly.centerPosition.x, y: self.screenFrame.height + 40) : off
                butterfly.flyPath(from: butterfly.centerPosition, to: goal, duration: 1.9, easeIn: true, style: exit, seed: exitSeed) {
                    butterfly.removeFromSuperview()
                    self.isBusy = false
                }
                if let little {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        little.flyPath(from: little.centerPosition, to: littleOff, duration: 1.9, easeIn: true, style: exit, seed: littleExitSeed) {
                            little.removeFromSuperview()
                        }
                    }
                }
                if let companion {
                    companion.flyPath(from: companion.centerPosition, to: companionOff, duration: 1.2, easeIn: true) {
                        companion.removeFromSuperview()
                    }
                }
            }
        }

        if let little {
            // Starts a moment behind, so it reads as following.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard self.visitID == currentVisitID, !didLeave else { return }
                little.flyPath(from: littleOff, to: littleRest, duration: 2.1, easeIn: false, style: arrival, seed: littleArrivalSeed) {
                    guard self.visitID == currentVisitID, !didLeave else { return }
                    little.startHover(style: .circle, scale: 0.9, speed: 1.8)
                }
            }
        }
        butterfly.flyPath(from: off, to: rest, duration: 2.0, easeIn: false, style: arrival, seed: arrivalSeed) {
            guard self.visitID == currentVisitID else { return }
            positionBubble(near: rest)
            butterfly.alphaValue = 1
            butterfly.startHover(style: hover)
            bubble.fadeIn()
            if let companion {
                companion.flyPath(from: companionOff, to: companionRest, duration: 1.6, easeIn: false) {
                    guard !didLeave else { return }
                    companion.alphaValue = 1
                    companion.startHover()
                }
            }

            // Created only once the butterfly has actually arrived and the
            // bubble is in its final on-screen spot — creating this upfront
            // (before the flight) computed its frame from the bubble's
            // still-off-screen position, which the horizontal offset math in
            // positionBubble doesn't keep off-screen (a wide bubble anchored
            // just past the edge extends back onto the visible screen even
            // though the butterfly itself hasn't arrived), so the close mark
            // showed up alone during the fly-in, well before the message did.
            // A real, visible button (only present for actionable messages,
            // like an update reminder) drawn inside the card's own reserved
            // bottom area — the same "one small window draws and handles
            // its own click" approach the close mark already uses, just
            // with a proper labeled control instead of an icon.
            // Created before the buttons so they stack above it.
            if checkIn != nil || onTapped != nil {
                self.shieldWindow = CardShieldWindow(frame: bubbleLocalRectOnScreen(bubble.bounds))
            }
            if let checkIn {
                self.choiceWindows = CheckInControls.present(
                    checkIn, bubble: bubble, butterfly: butterfly, frame: choiceFrameOnScreen,
                    record: { if recordsAnswer { CheckInStore.record(style: $0, choice: $1) } },
                    engaged: { holdOpen = true }, leave: { leaveNow() }
                )
            } else if let onTapped {
                let window = ChoiceButtonWindow(
                    frame: choiceFrameOnScreen(0),
                    title: actionTitle ?? "Update",
                    style: .accentCapsule,
                    dismissesOnClick: false,
                    feedback: .press
                ) {
                    holdOpen = true
                    updateObservers = UpdatingVisit.begin(bubble: bubble, butterfly: butterfly, buttonWindows: self.choiceWindows, leave: leaveNow)
                    onTapped()
                }
                self.choiceWindows = [window]
            }
            self.closeWindow = BubbleCloseWindow(frame: closeTargetFrameOnScreen()) {
                leaveNow()
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + restingSeconds) {
                if !holdOpen { leaveNow() }
            }
        }
        return RoamingMotion(
            edge: edge, rest: rest, assetIndex: butterfly.assetIndex, companionAssetIndex: companion?.assetIndex,
            arrival: arrival, arrivalSeed: arrivalSeed, hover: hover, exit: exit, exitSeed: exitSeed,
            littleOneAssetIndex: little?.assetIndex, littleArrivalSeed: littleArrivalSeed, littleExitSeed: littleExitSeed
        )
    }
}
