import AppKit

/// The 4-5 sizes offered by the menu's size slider (Config.butterflySizeIndex
/// picks one). `defaultIndex` matches the original hardcoded 56pt so
/// existing configs and the Kavii reveal's own fixed 20pt stay unaffected.
enum ButterflySize {
    static let widths: [CGFloat] = [36, 46, 56, 70, 86]
    static let labels: [String] = ["Small", "Cozy", "Default", "Large", "Extra Large"]
    static let defaultIndex = 2

    static func width(forIndex index: Int) -> CGFloat {
        widths.indices.contains(index) ? widths[index] : widths[defaultIndex]
    }
}

final class ButterflyView: NSView {

    private let leftWing = CALayer()
    private let rightWing = CALayer()
    /// Which design this one wears, including when it was picked at random.
    let assetIndex: Int

    init(
        center: CGPoint,
        pinnedAssetIndex: Int?,
        displayWidth: CGFloat = ButterflySize.widths[ButterflySize.defaultIndex],
        edgeClipped: Bool = false
    ) {
        assetIndex = WingAssets.resolve(pinnedIndex: pinnedAssetIndex)
        let asset = WingAssets.asset(at: assetIndex)
        let image = asset.image
        let pointSize = CGSize(
            width: CGFloat(image.width) / WingAssets.rasterScale,
            height: CGFloat(image.height) / WingAssets.rasterScale
        )
        // Scale so the actual ink (wingspan), not the raw canvas width, ends
        // up at displayWidth — the 9 source SVGs don't all fill their
        // viewBox by the same margin, so scaling off the full canvas made
        // some designs look noticeably smaller than others at the same
        // nominal size.
        let inkWidthPoints = max(asset.inkBounds.width / WingAssets.rasterScale, 1)
        let scale = displayWidth / inkWidthPoints
        let displaySize = CGSize(width: pointSize.width * scale, height: pointSize.height * scale)
        let frame = CGRect(
            x: center.x - displaySize.width / 2,
            y: center.y - displaySize.height / 2,
            width: displaySize.width,
            height: displaySize.height
        )
        super.init(frame: frame)
        wantsLayer = true
        buildWings(from: image, inkBounds: asset.inkBounds, displaySize: displaySize)
        startFlutter(edgeClipped: edgeClipped)
    }

    required init?(coder: NSCoder) { fatalError("unavailable") }

    /// The view's center, in its superview's coordinate space. Every caller
    /// outside this file (ScreenOverlay, DockedOverlay, KaviiRevealOverlay)
    /// thinks in terms of centers, so this is the only thing they should
    /// read or write — never `layer.position` directly. A plain NSView's
    /// backing layer keeps anchorPoint at (0, 0), and confirmed by direct
    /// instrumentation, AppKit resyncs the layer from the view's own `frame`
    /// (which only `setFrameOrigin`/`.frame =` update) during normal
    /// display passes — so a raw `layer.position = someCenter` looks right
    /// immediately but silently reverts once that sync happens, which
    /// previously made the resting butterfly's model position snap back to
    /// its pre-flight spot (sometimes off-window entirely).
    var centerPosition: CGPoint {
        get { CGPoint(x: frame.midX, y: frame.midY) }
        set { setFrameOrigin(CGPoint(x: newValue.x - frame.width / 2, y: newValue.y - frame.height / 2)) }
    }

    private func buildWings(from image: CGImage, inkBounds: CGRect, displaySize: CGSize) {
        guard let root = layer else { return }

        let fullWidth = image.width
        let fullHeight = image.height
        // Split at the ink content's own midpoint rather than the raw
        // canvas midpoint, so the seam sits on the butterfly's actual body
        // line even if the source SVG's padding isn't perfectly symmetric.
        let splitX = min(max(Int(inkBounds.midX.rounded()), 1), fullWidth - 1)
        guard
            let leftCG = image.cropping(to: CGRect(x: 0, y: 0, width: splitX, height: fullHeight)),
            let rightCG = image.cropping(to: CGRect(x: splitX, y: 0, width: fullWidth - splitX, height: fullHeight))
        else { return }

        let leftWidth = displaySize.width * CGFloat(splitX) / CGFloat(fullWidth)
        let rightWidth = displaySize.width - leftWidth

        leftWing.contents = leftCG
        leftWing.contentsScale = WingAssets.rasterScale
        leftWing.bounds = CGRect(x: 0, y: 0, width: leftWidth, height: displaySize.height)
        leftWing.anchorPoint = CGPoint(x: 1, y: 0.5)
        leftWing.position = CGPoint(x: displaySize.width / 2, y: displaySize.height / 2)

        rightWing.contents = rightCG
        rightWing.contentsScale = WingAssets.rasterScale
        rightWing.bounds = CGRect(x: 0, y: 0, width: rightWidth, height: displaySize.height)
        rightWing.anchorPoint = CGPoint(x: 0, y: 0.5)
        rightWing.position = CGPoint(x: displaySize.width / 2, y: displaySize.height / 2)

        root.addSublayer(leftWing)
        root.addSublayer(rightWing)

        root.shadowColor = NSColor.black.cgColor
        root.shadowOpacity = 0.18
        root.shadowRadius = 4
        root.shadowOffset = CGSize(width: 0, height: -2)
    }

    /// A flat horizontal scale squish reads as the wing shrinking rather
    /// than folding, since there's no sense of it turning in space. Perspec-
    /// tive on the root layer plus a Y-axis rotation hinged at each wing's
    /// anchorPoint (already pinned to its body-side edge) makes the tip
    /// genuinely foreshorten toward/away from the viewer as it swings —
    /// much closer to a real wing flap for the same animation cost.
    ///
    /// `edgeClipped` softens both the perspective depth and the flap angle
    /// — when this view is centered on a screen edge for left/right
    /// docking, only one wing is ever actually on screen (the window's own
    /// bounds hard-clip the other half), and that lone wing's hinge sits
    /// right on the clip line. The full-strength foreshortening was tuned
    /// for two wings meeting symmetrically at that hinge; on just one, the
    /// same rotation swings its far edge sharply toward/away from the clip
    /// boundary, reading as an odd warp rather than a clean flap — a flat
    /// 2D silhouette wouldn't have this problem, only the 3D perspective
    /// does once it's cropped in half.
    private func startFlutter(edgeClipped: Bool = false) {
        var perspective = CATransform3DIdentity
        perspective.m34 = edgeClipped ? -1.0 / 1400 : -1.0 / 600
        layer?.sublayerTransform = perspective

        let flapAmplitude: CGFloat = edgeClipped ? 0.55 : 1.15 // radians; short of pi/2 so the wing never goes fully edge-on

        let flutter = CABasicAnimation(keyPath: "transform.rotation.y")
        flutter.fromValue = 0
        flutter.toValue = flapAmplitude
        flutter.duration = 0.42
        flutter.autoreverses = true
        flutter.repeatCount = .infinity
        flutter.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        leftWing.add(flutter, forKey: "flutter")

        // The two wings' anchorPoints are mirrored (each pinned to its own
        // body-side edge), so mirroring the rotation's sign too is what
        // keeps both tips foreshortening together instead of one swinging
        // toward the viewer while the other swings away.
        let flutterDelayed = flutter.copy() as! CABasicAnimation
        flutterDelayed.fromValue = 0
        flutterDelayed.toValue = -flapAmplitude
        flutterDelayed.beginTime = CACurrentMediaTime() + 0.02
        rightWing.add(flutterDelayed, forKey: "flutter")
    }

    // MARK: Wing rhythm

    /// Three things set how fast the wings beat, and they multiply: the
    /// check-ins' own slow-down or speed-up (`externalRate`), the butterfly's
    /// mood of the moment (`characterRate`: quick in flight, a held beat when
    /// gliding, relaxed when resting), and how lively this one is by nature
    /// (`flapScale`, higher for the little one).
    private var externalRate: CGFloat = 1
    private var characterRate: CGFloat = 1
    /// Set once it has picked up an 11:11 wish: it then leaves upwards.
    private(set) var carriesWish = false

    func carryWish() {
        carriesWish = true
        let wish = CALayer()
        wish.frame = CGRect(x: bounds.midX - 3, y: 0, width: 6, height: 6)
        wish.cornerRadius = 3
        wish.backgroundColor = NSColor(calibratedRed: 1, green: 0.83, blue: 0.55, alpha: 1).cgColor
        wish.shadowColor = wish.backgroundColor
        wish.shadowOpacity = 0.8
        wish.shadowRadius = 4
        wish.shadowOffset = .zero
        layer?.addSublayer(wish)
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 0
        breathe.toValue = 1
        breathe.duration = 0.4
        wish.add(breathe, forKey: "arrive")
        // A docked butterfly stays on screen, so the wish does not stay on it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            wish.removeFromSuperlayer()
            self?.carriesWish = false
        }
    }

    var flapScale: CGFloat = 1 { didSet { applyRate() } }
    private var rhythmGeneration = 0

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Temporarily slows (rate < 1) or restores (rate = 1) the wing-flutter
    /// without restarting or jumping it — used by the Breathe-with-me
    /// check-in so the butterfly's own motion visibly settles in time with
    /// the breathing prompt, then speeds back up once it's done.
    func setFlutterRate(_ rate: CGFloat) {
        externalRate = rate
        applyRate()
    }

    private func setCharacterRate(_ rate: CGFloat) {
        characterRate = rate
        applyRate()
    }

    /// Changing a layer's `speed` alone would jump the animation's phase at
    /// the moment of the change; capturing its current local time into
    /// `timeOffset` first (the standard CALayer pause/resume recipe,
    /// generalized to any rate) keeps it continuous.
    private func applyRate() {
        let rate = externalRate * characterRate * flapScale
        for wing in [leftWing, rightWing] {
            let pausedTime = wing.convertTime(CACurrentMediaTime(), from: nil)
            wing.speed = Float(rate)
            wing.timeOffset = pausedTime
            wing.beginTime = CACurrentMediaTime()
        }
    }

    /// While resting: a relaxed beat, now and then a slow, held one.
    private func startRestingRhythm() {
        rhythmGeneration += 1
        let generation = rhythmGeneration
        setCharacterRate(reducesMotion ? 1 : 0.75)
        guard !reducesMotion else { return }
        func scheduleHeldBeat() {
            DispatchQueue.main.asyncAfter(deadline: .now() + .random(in: 1.8...4.0)) { [weak self] in
                guard let self, self.rhythmGeneration == generation else { return }
                self.setCharacterRate(0.25)
                DispatchQueue.main.asyncAfter(deadline: .now() + .random(in: 0.35...0.7)) { [weak self] in
                    guard let self, self.rhythmGeneration == generation else { return }
                    self.setCharacterRate(0.75)
                    scheduleHeldBeat()
                }
            }
        }
        scheduleHeldBeat()
    }

    // MARK: Hovering

    /// Holding position next to a message, so it reads as steadily still-
    /// flying in place rather than freezing. The keyframe path animates the
    /// *presentation* layer only (the model position, i.e. `centerPosition`/
    /// `frame`, never changes), so a subsequent flyPath reading
    /// `centerPosition` for its `from` point still gets the true rest point.
    /// Path coordinates are in the layer's own origin space (anchorPoint
    /// (0, 0)), so they're built relative to the current frame origin.
    func startHover(style: HoverStyle = .circle, scale: CGFloat = 1, speed: Double = 1) {
        guard let layer else { return }
        let plan = HoverPlan.make(reducesMotion ? .bob : style, scale: reducesMotion ? scale * 0.5 : scale, speed: speed)
        let origin = frame.origin
        let path = CGMutablePath()
        path.move(to: origin)
        for offset in plan.offsets.dropFirst() {
            path.addLine(to: CGPoint(x: origin.x + offset.x, y: origin.y + offset.y))
        }
        path.closeSubpath()

        let orbit = CAKeyframeAnimation(keyPath: "position")
        orbit.path = path
        orbit.duration = plan.duration
        orbit.calculationMode = .paced
        orbit.repeatCount = .infinity
        layer.add(orbit, forKey: "hoverOrbit")

        // Starts and ends level, so landing into the hover has no tilt jump.
        let sway = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        sway.values = [0, 0.06, 0, -0.06, 0]
        sway.duration = 2.4
        sway.calculationMode = .cubic
        sway.repeatCount = .infinity
        layer.add(sway, forKey: "hoverSway")
        startRestingRhythm()
    }

    /// Stops the idle hover — call before starting a new flyPath, since
    /// flyPath's own tilt animation targets the same rotation.z component.
    ///
    /// The hover only ever moves the *presentation* layer, so just removing
    /// it would snap the butterfly from wherever it was in its little orbit
    /// back to the rest point (up to a dozen points, and only sometimes,
    /// depending on the moment — it read as a glitch right as the card
    /// started to leave). So first make the real position and tilt equal
    /// what is on screen, then remove the animation: nothing moves.
    func stopHover() {
        rhythmGeneration += 1
        if let layer, layer.animation(forKey: "hoverOrbit") != nil, let shown = layer.presentation() {
            let position = shown.position
            let tilt = (shown.value(forKeyPath: "transform.rotation.z") as? NSNumber)?.doubleValue ?? 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: "hoverOrbit")
            layer.removeAnimation(forKey: "hoverSway")
            setFrameOrigin(position)
            layer.transform = CATransform3DMakeRotation(CGFloat(tilt), 0, 0, 1)
            CATransaction.commit()
        } else {
            layer?.removeAnimation(forKey: "hoverOrbit")
            layer?.removeAnimation(forKey: "hoverSway")
        }
        setCharacterRate(1)
    }

    // MARK: Flying

    /// Moves the view from `from` to `to` (both centers, in superview
    /// coordinates) along a curved, eased path (see FlightPlan) with the
    /// wings beating faster, a short glide partway, and a flare on landing.
    /// Pass the same `style` and `seed` to fly it exactly the same way again.
    /// Sets the final model position immediately (via `centerPosition`, not
    /// `layer.position` — see its doc comment) so there's no snap-back once
    /// the animation ends.
    func flyPath(from: CGPoint, to: CGPoint, duration: CFTimeInterval, easeIn: Bool, style: FlightStyle? = nil, seed: UInt64? = nil, completion: (() -> Void)?) {
        guard let layer = layer else { return }
        let calm = reducesMotion
        let plan = FlightPlan.make(
            from: from, to: to,
            style: style ?? FlightStyle.allCases.randomElement()!,
            seed: seed ?? UInt64.random(in: 1...UInt64.max),
            arriving: !easeIn, calm: calm
        )

        // The keyframe animation drives the layer's raw `position`, which
        // is origin-space (anchorPoint (0, 0)), while the plan's points are
        // centers — so every point is offset by this constant to convert.
        let halfSize = CGPoint(x: frame.width / 2, y: frame.height / 2)
        let cgPath = CGMutablePath()
        for (index, step) in plan.steps.enumerated() {
            let point = CGPoint(x: step.point.x - halfSize.x, y: step.point.y - halfSize.y)
            if index == 0 { cgPath.move(to: point) } else { cgPath.addLine(to: point) }
        }

        // Carry any leftover tilt (from stopHover) into the flight and fade
        // it out, so the take-off starts exactly where it was.
        let startTilt = atan2(layer.transform.m12, layer.transform.m11)
        let tilts = plan.steps.enumerated().map { index, step in
            step.tilt + startTilt * (1 - CGFloat(index) / CGFloat(plan.steps.count - 1))
        }
        centerPosition = to // final model value, set up front via the view's own frame API
        layer.transform = CATransform3DIdentity

        let anim = CAKeyframeAnimation(keyPath: "position")
        anim.path = cgPath
        anim.duration = duration
        anim.calculationMode = .cubic
        anim.fillMode = .forwards
        layer.add(anim, forKey: "flight")

        let tilt = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        tilt.values = tilts.map { NSNumber(value: Double($0)) }
        tilt.duration = duration
        tilt.calculationMode = .cubic
        tilt.fillMode = .forwards
        layer.add(tilt, forKey: "tilt")

        if !calm {
            let depth = CAKeyframeAnimation(keyPath: "transform.scale")
            depth.values = plan.steps.map { NSNumber(value: Double($0.scale)) }
            depth.duration = duration
            depth.calculationMode = .cubic
            layer.add(depth, forKey: "depth")
        }

        // Wings: quick while flying, a short held glide partway, a flare
        // just before landing.
        rhythmGeneration += 1
        let generation = rhythmGeneration
        if calm {
            setCharacterRate(1)
        } else {
            setCharacterRate(1.5)
            let glideAt = duration * Double.random(in: 0.3...0.5)
            DispatchQueue.main.asyncAfter(deadline: .now() + glideAt) { [weak self] in
                guard let self, self.rhythmGeneration == generation else { return }
                self.setCharacterRate(0.3)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard let self, self.rhythmGeneration == generation else { return }
                    self.setCharacterRate(1.5)
                }
            }
            if !easeIn {
                DispatchQueue.main.asyncAfter(deadline: .now() + duration * 0.8) { [weak self] in
                    guard let self, self.rhythmGeneration == generation else { return }
                    self.setCharacterRate(2.0)
                }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            if let self, self.rhythmGeneration == generation { self.setCharacterRate(1) }
            completion?()
        }
    }
}
