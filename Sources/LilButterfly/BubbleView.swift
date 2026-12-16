import AppKit

final class BubbleView: NSView {

    private let effectView = NSVisualEffectView()
    private let label = NSTextView(frame: .zero)
    private let dotsContainer = NSView()
    private var didRevealText = false
    private var textBox = CGRect.zero
    /// The 11:11 card has its own centred layout and serif lettering.
    private var isWishCard = false

    static let wishInk = NSColor(calibratedRed: 1, green: 0.83, blue: 0.55, alpha: 1)

    static func wishFont(size: CGFloat) -> NSFont {
        let plain = NSFont.systemFont(ofSize: size)
        guard let serif = plain.fontDescriptor.withDesign(.serif) else { return plain }
        return NSFont(descriptor: serif.withSymbolicTraits(.italic), size: size) ?? plain
    }

    private var textAttributes: [NSAttributedString.Key: Any] {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        return isWishCard
            ? [.font: Self.wishFont(size: 15), .foregroundColor: NSColor.white.withAlphaComponent(0.92), .paragraphStyle: centred]
            : [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white]
    }

    /// Classic chat-bubble corner radius (not a full pill). Deliberately well
    /// under half the minimum card height (~36pt for a one-line message) so
    /// even short messages keep visible flat edges instead of rounding back
    /// into a capsule — a radius close to height/2 looked identical to the
    /// old pill shape for exactly that common case.
    private static let cornerRadius: CGFloat = 12

    /// The only interactive region gets its own tiny window so the
    /// full-screen overlay can remain click-through. Inset evenly from the
    /// card's top-right corner (rather than the previous frame, which
    /// overshot the card's top edge by 1pt and sat almost flush with the
    /// right edge, reading as misaligned against the card's rounded corner).
    /// A precise 20x20 corner target was reported hard to actually land a
    /// click on — still true even after one round of down-left-only
    /// padding, per repeated testing. The visible × mark stays exactly
    /// that size (BubbleCloseWindow always centers it within whatever
    /// frame it's given) — only the invisible clickable area grows, now
    /// symmetrically in every direction, including past the card's own
    /// edge into the transparent overlay beyond it (harmless: nothing
    /// else is there to compete for that space, and it only makes the
    /// target more forgiving for a click that overshoots the corner).
    var closeTargetFrame: CGRect {
        let visibleSize: CGFloat = 20
        let margin: CGFloat = 6
        let hitPadding: CGFloat = 16
        let visibleOrigin = CGPoint(x: frame.width - margin - visibleSize, y: frame.height - margin - visibleSize)
        return CGRect(
            x: visibleOrigin.x - hitPadding,
            y: visibleOrigin.y - hitPadding,
            width: visibleSize + hitPadding * 2,
            height: visibleSize + hitPadding * 2
        )
    }

    /// Where a card's bottom edge goes, keeping all of it on screen and below
    /// the camera notch. `topSafeInset` is 0 on screens without one.
    static func clampedY(_ preferred: CGFloat, height: CGFloat, screenHeight: CGFloat, topSafeInset: CGFloat) -> CGFloat {
        max(8, min(preferred, screenHeight - topSafeInset - height - 8))
    }

    private static let choiceRowHeight: CGFloat = 32
    private var choiceFrames: [CGRect] = []

    /// The rect for one choice slot in the reserved bottom row, inside the
    /// same rounded rectangle as the message — not a separate floating pill
    /// below it. The same closeTargetFrame pattern, generalized from one
    /// button (the update reminder) to N (every check-in style). A single
    /// choice keeps the update button's existing fixed 116pt-wide centered
    /// look; more than one spreads evenly across the card's content width.
    func choiceFrame(at index: Int) -> CGRect {
        guard choiceFrames.indices.contains(index) else { return .zero }
        return choiceFrames[index]
    }

    enum IllustrationChoice {
        case automatic
        case none
        case kind(IllustrationKind)
    }

    private var illustrationView: IllustrationView?
    private static let illustrationSize: CGFloat = 30
    private static let illustrationGap: CGFloat = 10

    /// Confetti and sparkles around the card, for a celebration.
    private let celebrates: Bool

    init(message: String, choiceLabels: [String] = [], checkInStyle: CheckInStyle? = nil, illustration: IllustrationChoice = .automatic, alternateTexts: [String] = [], celebrates: Bool = false) {
        self.celebrates = celebrates
        super.init(frame: .zero)
        wantsLayer = true
        effectView.material = .hudWindow
        // Blurs what is behind the overlay window, so text on screen
        // doesn't read through the card.
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1
        effectView.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        let sheen = CAGradientLayer()
        sheen.colors = [
            NSColor.white.withAlphaComponent(0.14).cgColor,
            NSColor.white.withAlphaComponent(0.02).cgColor,
            NSColor.clear.cgColor,
        ]
        sheen.locations = [0, 0.28, 0.72]
        sheen.startPoint = CGPoint(x: 0.1, y: 1)
        sheen.endPoint = CGPoint(x: 0.9, y: 0)
        effectView.layer?.addSublayer(sheen)
        addSubview(effectView)

        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        alphaValue = 0

        label.string = message
        isWishCard = checkInStyle == .elevenEleven
        let font = isWishCard ? Self.wishFont(size: 15) : NSFont.systemFont(ofSize: 13)
        label.font = font
        label.textColor = .white
        label.drawsBackground = false
        label.isEditable = false
        label.isSelectable = false
        label.isRichText = false
        label.textContainerInset = .zero
        label.textContainer?.lineFragmentPadding = 0
        label.textContainer?.lineBreakMode = .byWordWrapping
        label.textContainer?.widthTracksTextView = false
        label.textContainer?.heightTracksTextView = false
        label.alphaValue = 0 // revealed after the typing-dots beat, see revealText()
        label.textStorage?.setAttributedString(NSAttributedString(string: message, attributes: textAttributes))
        addSubview(label)

        let maxWidth: CGFloat = checkInStyle == .favoriteColor ? 380 : 360
        let kind: IllustrationKind?
        switch illustration {
        case .automatic: kind = IllustrationKind.resolve(message: message, checkInStyle: checkInStyle)
        case .none: kind = nil
        case .kind(let chosen): kind = chosen
        }
        // An illustration takes a column on the left; the text shifts right
        // by its width plus a gap instead of the card just getting taller.
        let illustrationColumn: CGFloat = kind.map { $0.size.width + Self.illustrationGap } ?? 0
        // 14pt left inset + 26pt on the right to clear the close (✕) button
        // that sits in the top-right corner (see closeTargetFrame above).
        let horizontalPadding: CGFloat = isWishCard ? 40 : 40 + illustrationColumn
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let naturalMeasured = (message as NSString).boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes
        )
        // Pick the compact width from the natural one-line measurement, then
        // measure again at that final width. The second pass is important:
        // resizing a medium-length sentence can create an extra wrapped line.
        let minimumChoiceWidth: CGFloat
        switch checkInStyle {
        case .favoriteColor: minimumChoiceWidth = 360
        case .moodPicker, .energySlider: minimumChoiceWidth = 300
        default: minimumChoiceWidth = choiceLabels.isEmpty ? 0 : 270
        }
        // The illustration column widens the card rather than eating into
        // the text: cards whose text gets replaced live (countdowns,
        // closing lines) were measured against the old text width, and a
        // narrower one would wrap them into a line the fixed height clips.
        let width = isWishCard ? 224 : min(maxWidth, max(150, ceil(naturalMeasured.width) + horizontalPadding, minimumChoiceWidth + illustrationColumn))
        let textWidth = width - horizontalPadding

        // Ask TextKit for the height of the actual laid-out glyphs. Unlike
        // NSTextField's intrinsicContentSize, this cannot silently return a
        // one-line height for a wrapped message.
        guard let textContainer = label.textContainer, let layoutManager = label.layoutManager else { return }
        textContainer.containerSize = CGSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        let usedRect = layoutManager.usedRect(for: textContainer)
        let messageHeight = ceil(max(usedRect.height, font.ascender - font.descender + font.leading))
        // Replies and closing lines replace the message in place, so the box
        // has to fit the tallest of them, not just the opening question.
        let textHeight = alternateTexts.reduce(messageHeight) { tallest, text in
            let bounds = (text as NSString).boundingRect(
                with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attributes
            )
            return max(tallest, ceil(bounds.height))
        }
        // One small button in the middle: stretched across the card, its tap
        // animation pushed it past the edge.
        choiceFrames = isWishCard
            ? [CGRect(x: (width - 100) / 2, y: 14, width: 100, height: 30)]
            : Self.makeChoiceFrames(labels: choiceLabels, width: width, style: checkInStyle)
        let rowCount = choiceFrames.reduce(into: 0) { result, choiceFrame in
            result = max(result, Int((choiceFrame.minY - 10) / (Self.choiceRowHeight + 6)) + 1)
        }
        let choiceAreaHeight: CGFloat = choiceLabels.isEmpty ? 0 : 18 + CGFloat(rowCount) * Self.choiceRowHeight + CGFloat(max(0, rowCount - 1)) * 6
        // At least as tall as the illustration, with the text centered
        // beside it when it's a single short line.
        let contentHeight = max(textHeight, kind == nil ? 0 : Self.illustrationSize)
        // Wish card, bottom to top: button, words, then the big 11:11.
        let wishTextY: CGFloat = 54
        let height = isWishCard
            ? wishTextY + textHeight + 6 + (kind?.size.height ?? 0) + 14
            : contentHeight + 20 + choiceAreaHeight
        frame = CGRect(x: 0, y: 0, width: width, height: height)
        effectView.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let radius = min(Self.cornerRadius, height / 2)
        effectView.layer?.cornerRadius = radius
        // Behind-window blur ignores layer corners; only a mask rounds it.
        effectView.maskImage = Self.roundedMask(radius: radius)
        effectView.layer?.sublayers?.first(where: { $0 is CAGradientLayer })?.frame = effectView.bounds
        let contentY = 10 + choiceAreaHeight
        textBox = isWishCard
            ? CGRect(x: 20, y: wishTextY, width: textWidth, height: textHeight)
            : CGRect(x: 14 + illustrationColumn, y: contentY + (contentHeight - textHeight) / 2, width: textWidth, height: textHeight)
        label.isVerticallyResizable = false
        label.frame = textBox
        placeText(message)
        if let kind {
            let art = IllustrationView(kind: kind, size: kind.size)
            art.setFrameOrigin(isWishCard
                ? CGPoint(x: (width - kind.size.width) / 2, y: textBox.maxY + 6)
                : CGPoint(x: 14, y: contentY + (contentHeight - Self.illustrationSize) / 2))
            addSubview(art)
            illustrationView = art
        }

        setUpDots(in: label.frame)
        if isWishCard { dotsContainer.setFrameOrigin(CGPoint(x: (width - dotsContainer.frame.width) / 2, y: dotsContainer.frame.minY)) }
        addSubview(dotsContainer)
    }

    required init?(coder: NSCoder) { fatalError("unavailable") }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    private static func makeChoiceFrames(labels: [String], width: CGFloat, style: CheckInStyle?) -> [CGRect] {
        guard !labels.isEmpty else { return [] }
        let padding: CGFloat = 14
        let isChipLayout = style == .smilePrompt || style == .gratitudeTap || style == .pickAWord
        // Chips get extra breathing room between them (vs. the equal-slot
        // emoji/heart row) because a tapped chip scales up in place — too
        // tight a gap and a selected chip's growth edge runs straight into
        // its neighbor's own window, which is what read as "cut off" when
        // multiple chips sat close together. See ChoiceButtonWindow's
        // per-button headroom for the matching fix on the other axis.
        let spacing: CGFloat = isChipLayout ? 10 : 6
        let contentWidth = width - padding * 2
        guard isChipLayout else {
            let slotWidth = (contentWidth - spacing * CGFloat(labels.count - 1)) / CGFloat(labels.count)
            return labels.indices.map { index in
                CGRect(x: padding + CGFloat(index) * (slotWidth + spacing), y: 10, width: slotWidth, height: choiceRowHeight)
            }
        }

        let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        var result: [CGRect] = []
        var x = padding
        var y: CGFloat = 10
        for label in labels {
            let measured = (label as NSString).size(withAttributes: [.font: font])
            let chipWidth = min(contentWidth, max(58, ceil(measured.width) + 24))
            if x > padding && x + chipWidth > width - padding {
                x = padding
                y += choiceRowHeight + spacing
            }
            result.append(CGRect(x: x, y: y, width: chipWidth, height: choiceRowHeight))
            x += chipWidth + spacing
        }
        return result
    }

    /// A brief "..." pulse shown in place of the text, like a chat message
    /// arriving, before revealText() cross-fades to the real message. Sized
    /// to sit within the same box the label already occupies, so the card
    /// doesn't resize/pop when the text appears.
    private func setUpDots(in labelFrame: CGRect) {
        let dotSize: CGFloat = 5
        let spacing: CGFloat = 5
        dotsContainer.frame = CGRect(
            x: labelFrame.minX, y: labelFrame.minY,
            width: dotSize * 3 + spacing * 2, height: labelFrame.height
        )
        dotsContainer.wantsLayer = true
        for i in 0..<3 {
            let dot = CALayer()
            dot.backgroundColor = NSColor.white.withAlphaComponent(0.85).cgColor
            dot.cornerRadius = dotSize / 2
            dot.frame = CGRect(
                x: CGFloat(i) * (dotSize + spacing),
                y: (dotsContainer.bounds.height - dotSize) / 2,
                width: dotSize, height: dotSize
            )
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.3
            pulse.toValue = 1.0
            pulse.duration = 0.5
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulse.beginTime = CACurrentMediaTime() + Double(i) * 0.15
            dot.add(pulse, forKey: "pulse")
            dotsContainer.layer?.addSublayer(dot)
        }
    }

    /// Cross-fades from the typing dots to the actual message text.
    private func revealText() {
        guard !didRevealText else { return }
        didRevealText = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            dotsContainer.animator().alphaValue = 0
            label.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            self?.dotsContainer.removeFromSuperview()
        })
    }

    /// Swaps the label's text instantly, no fade — used by the energy
    /// slider's live drag updates, where a per-pixel cross-fade would look
    /// laggy rather than smooth. Same didRevealText/dotsContainer guard as
    /// revealReply, in case a drag happens before the typing-dots-to-text
    /// reveal timer (scheduled from fadeIn) has fired.
    func setLiveText(_ text: String) {
        didRevealText = true
        dotsContainer.removeFromSuperview()
        placeText(text)
        label.alphaValue = 1
    }

    /// Sets the label's text and centers it in the space reserved for it.
    private func placeText(_ text: String) {
        label.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: textAttributes))
        guard let textContainer = label.textContainer, let layoutManager = label.layoutManager else { return }
        layoutManager.ensureLayout(for: textContainer)
        let height = min(textBox.height, ceil(layoutManager.usedRect(for: textContainer).height))
        label.frame = CGRect(x: textBox.minX, y: textBox.midY - height / 2, width: textBox.width, height: height)
    }

    /// Zero-tap breathing guide: a small circle grows once (breathe in),
    /// then shrinks back (breathe out), animating its own `frame` rather
    /// than a layer transform — an NSView's frame can be driven straight
    /// through NSAnimationContext without the anchor-point correction
    /// fadeOut needs, since AppKit recomputes the centered position from
    /// the frame at every step instead of scaling around a fixed anchor.
    func startBreathing(completion: @escaping () -> Void) {
        let restDiameter: CGFloat = 14
        let maxDiameter: CGFloat = 40
        let strip = choiceFrame(at: 0)
        let center = CGPoint(x: strip.midX, y: strip.midY)
        func frame(for diameter: CGFloat) -> CGRect {
            CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        }
        let circle = NSView(frame: frame(for: restDiameter))
        circle.wantsLayer = true
        circle.layer?.backgroundColor = NSColor.systemTeal.withAlphaComponent(0.85).cgColor
        circle.layer?.cornerRadius = restDiameter / 2
        addSubview(circle)

        setLiveText(CheckInContent.breatheInLine)
        Haptics.tap()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 5
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            circle.animator().frame = frame(for: maxDiameter)
            circle.layer?.cornerRadius = maxDiameter / 2
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.setLiveText(CheckInContent.breatheOutLine)
            Haptics.tap()
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 5
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                circle.animator().frame = frame(for: restDiameter)
                circle.layer?.cornerRadius = restDiameter / 2
            }, completionHandler: {
                circle.removeFromSuperview()
                Haptics.tap()
                completion()
            })
        })
    }

    /// Zero-tap 20-20-20 pacing: a ring that visibly depletes over
    /// `seconds`, with a per-second callback so the caller can show the
    /// count ticking down — states the well-known rule and actually paces
    /// it, instead of just naming it and leaving the user to self-time it.
    func startCountdownRing(seconds: Int, onSecondTick: @escaping (Int) -> Void, completion: @escaping () -> Void) {
        let diameter: CGFloat = 28
        let strip = choiceFrame(at: 0)
        let center = CGPoint(x: strip.midX, y: strip.midY)
        let rect = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)

        let ring = CAShapeLayer()
        ring.frame = rect
        ring.path = CGPath(ellipseIn: CGRect(origin: .zero, size: rect.size).insetBy(dx: 2, dy: 2), transform: nil)
        ring.fillColor = NSColor.clear.cgColor
        ring.strokeColor = NSColor.systemTeal.cgColor
        ring.lineWidth = 3
        ring.lineCap = .round
        ring.strokeEnd = 1
        layer?.addSublayer(ring)

        let anim = CABasicAnimation(keyPath: "strokeEnd")
        anim.fromValue = 1
        anim.toValue = 0
        anim.duration = Double(seconds)
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.fillMode = .forwards
        anim.isRemovedOnCompletion = false
        ring.add(anim, forKey: "countdown")

        var remaining = seconds
        onSecondTick(remaining)
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
            remaining -= 1
            if remaining <= 0 {
                timer.invalidate()
                ring.removeFromSuperlayer()
                completion()
            } else {
                onSecondTick(remaining)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Zero-tap blink cycle — distinct from the 20-20-20 countdown ring,
    /// deliberately much shorter: a pair of illustrated eyes blink shut and
    /// open again a few times, paced slowly enough to actually follow
    /// rather than just glanced at. Targets the blink-rate drop screens
    /// cause (a dry-eye/tear-film problem), which the 20-20-20 break
    /// doesn't touch at all.
    func startBlinkBreak(cycles: Int = 4, completion: @escaping () -> Void) {
        let strip = choiceFrame(at: 0)
        let eyes = IllustrationView(kind: .eyes, size: CGSize(width: 44, height: 30))
        eyes.setFrameOrigin(CGPoint(x: strip.midX - 22, y: strip.midY - 15))
        addSubview(eyes)
        eyes.playEntrance()
        setLiveText("Blink slowly with me…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            eyes.blink(times: cycles) {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    eyes.animator().alphaValue = 0
                }, completionHandler: {
                    eyes.removeFromSuperview()
                    completion()
                })
            }
        }
    }

    private var updatingBar: CALayer?
    private var updatingSegment: CALayer?

    /// Shown in place of the Update Now button once it's tapped: a thin
    /// track with a short accent segment sliding across it, repeating.
    /// Indeterminate on purpose — the download/install reports no real
    /// progress, and Apple's HIG says to use an indeterminate indicator
    /// when the duration is unknown rather than fake a percentage. The
    /// text crossfades (revealReply) rather than swapping instantly.
    func showUpdating() {
        revealReply("Updating Butterfly…")
        let strip = choiceFrame(at: 0)
        let trackWidth = strip.width * 0.6
        let track = CALayer()
        track.frame = CGRect(x: strip.midX - trackWidth / 2, y: strip.midY - 1.5, width: trackWidth, height: 3)
        track.cornerRadius = 1.5
        track.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        track.masksToBounds = true

        let segmentWidth = trackWidth * 0.3
        let segment = CALayer()
        segment.frame = CGRect(x: 0, y: 0, width: segmentWidth, height: 3)
        segment.cornerRadius = 1.5
        segment.backgroundColor = NSColor.controlAccentColor.cgColor
        track.addSublayer(segment)

        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = -segmentWidth / 2
        slide.toValue = trackWidth + segmentWidth / 2
        slide.duration = 1.1
        slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        slide.repeatCount = .infinity
        segment.add(slide, forKey: "slide")

        track.opacity = 0
        layer?.addSublayer(track)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.25
        track.add(fade, forKey: "fadeIn")
        track.opacity = 1
        updatingBar = track
        updatingSegment = segment
    }

    /// The finish line: the sliding segment grows from wherever it is
    /// right now to fill the whole track (no jump — it starts from the
    /// segment's on-screen position, not its model position), and the
    /// text crossfades to the completion line.
    func showUpdateComplete(_ text: String) {
        revealReply(text)
        guard let track = updatingBar, let segment = updatingSegment else { return }
        let current = segment.presentation()?.frame ?? segment.frame
        segment.removeAnimation(forKey: "slide")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        segment.frame = current
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.45)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        segment.frame = CGRect(x: 0, y: 0, width: track.bounds.width, height: track.bounds.height)
        CATransaction.commit()
    }

    func showUpdateFailed(_ text: String) {
        revealReply(text)
        guard let track = updatingBar else { return }
        updatingBar = nil
        updatingSegment = nil
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        CATransaction.setCompletionBlock { track.removeFromSuperlayer() }
        track.opacity = 0
        CATransaction.commit()
    }

    func fadeIn() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.5
            animator().alphaValue = 1
        }
        // Grow in from 96% rather than only fading — the card reads as
        // arriving with the butterfly instead of materializing in place.
        // AppKit anchors this layer at its bottom-left and the overlays
        // position the card by its frame, so instead of moving the anchor
        // (which would fight that), scale around the center by wrapping
        // the scale in a translate there and back.
        if let layer {
            let c = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
            var t = CATransform3DMakeTranslation(-c.x, -c.y, 0)
            t = CATransform3DConcat(t, CATransform3DMakeScale(0.96, 0.96, 1))
            t = CATransform3DConcat(t, CATransform3DMakeTranslation(c.x, c.y, 0))
            let grow = CASpringAnimation(keyPath: "transform")
            grow.fromValue = t
            grow.toValue = CATransform3DIdentity
            grow.damping = 14
            grow.stiffness = 170
            grow.duration = grow.settlingDuration
            layer.add(grow, forKey: "growIn")
        }
        // The illustration lands just after the card, like it hopped on.
        illustrationView?.playEntrance(delay: 0.18)
        if celebrates { startCelebration() }
        // Tied to fadeIn (the moment the card is actually visible) rather
        // than init, since the card is typically created well before it's
        // shown (e.g. during the fly-in animation) — timing this from init
        // would let the dots-to-text swap happen off-screen, unseen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.revealText()
        }
    }

    // MARK: - Celebration

    /// The little shows birthday cards put on, always behind the card so the
    /// text stays clear.
    enum Reaction {
        case blowOut, sparkles, balloons, sprinkles

        static func forBirthday(style: CheckInStyle, label: String) -> Reaction? {
            switch style {
            case .birthdayWish: return .blowOut
            case .birthdayGift:
                if label.contains("🎁") { return .sparkles }
                if label.contains("🎈") { return .balloons }
                return .sprinkles
            default: return nil
            }
        }
    }

    /// The 11:11 writing gathers into a point of light for the butterfly.
    func gatherWish(done: @escaping () -> Void) {
        guard let illustrationView else { return done() }
        illustrationView.gatherWish(done: done)
    }

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// `grand` (the birthday itself) adds balloons to the candle's confetti.
    func react(_ reaction: Reaction, grand: Bool = false) {
        if reaction == .blowOut { illustrationView?.blowOutCandle() }
        guard !reducesMotion, layer != nil else { return }
        switch reaction {
        case .blowOut:
            emitAround(Self.confettiCells(), burst: 6, settle: 0.8, burstSeconds: 0.6, stopAfter: 3)
            if grand { emitBesideCard(Self.balloonCells(), up: true) }
        case .sparkles:
            emitAround(Self.sparkleCells(), burst: 6, settle: 0, burstSeconds: 0.5, stopAfter: 0.7)
        case .balloons:
            emitBesideCard(Self.balloonCells(), up: true)
        case .sprinkles:
            emitBesideCard(Self.sprinkleCells(), up: false)
        }
    }

    /// Confetti from the card's edge that settles to a gentle drift and stops
    /// by itself; skipped when the system asks for reduced motion.
    private func startCelebration() {
        guard !reducesMotion else { return }
        emitAround(Self.confettiCells(), burst: 5, settle: 0.8, burstSeconds: 0.5, stopAfter: 4.5)
    }

    private func emitAround(_ cells: [CAEmitterCell], burst: Float, settle: Float, burstSeconds: TimeInterval, stopAfter: TimeInterval) {
        let emitter = CAEmitterLayer()
        emitter.emitterShape = .rectangle
        emitter.emitterMode = .outline
        emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
        emitter.emitterSize = bounds.size
        run(emitter, cells: cells, burst: burst, settle: settle, burstSeconds: burstSeconds, stopAfter: stopAfter)
    }

    /// Balloons rise, or sprinkles fall, along both sides of the card.
    private func emitBesideCard(_ cells: [CAEmitterCell], up: Bool) {
        for x in [bounds.minX - 12, bounds.maxX + 12] {
            let emitter = CAEmitterLayer()
            emitter.emitterShape = .line
            emitter.emitterPosition = CGPoint(x: x, y: up ? bounds.minY - 4 : bounds.maxY + 4)
            emitter.emitterSize = CGSize(width: 0, height: 0)
            let copies = cells.map { cell -> CAEmitterCell in
                let copy = cell.copy() as! CAEmitterCell
                copy.emissionLongitude = up ? .pi / 2 : -.pi / 2
                return copy
            }
            run(emitter, cells: copies, burst: 3, settle: 0, burstSeconds: 1.2, stopAfter: 1.2)
        }
    }

    private func run(_ emitter: CAEmitterLayer, cells: [CAEmitterCell], burst: Float, settle: Float, burstSeconds: TimeInterval, stopAfter: TimeInterval) {
        guard let layer else { return }
        emitter.emitterCells = cells
        emitter.renderMode = .unordered
        emitter.zPosition = -1
        emitter.birthRate = burst
        layer.addSublayer(emitter)
        DispatchQueue.main.asyncAfter(deadline: .now() + burstSeconds) { emitter.birthRate = settle }
        DispatchQueue.main.asyncAfter(deadline: .now() + stopAfter) { emitter.birthRate = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + stopAfter + 8) { emitter.removeFromSuperlayer() }
    }

    private static func particle(width: CGFloat, height: CGFloat, draw: @escaping (CGRect) -> NSBezierPath) -> CGImage? {
        NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            NSColor.white.setFill()
            draw(rect).fill()
            return true
        }.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private static let partyColors: [NSColor] = [
        NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.6, alpha: 1),
        NSColor(calibratedRed: 1.0, green: 0.8, blue: 0.3, alpha: 1),
        NSColor(calibratedRed: 0.45, green: 0.8, blue: 1.0, alpha: 1),
        NSColor(calibratedRed: 0.7, green: 0.55, blue: 1.0, alpha: 1),
        NSColor(calibratedRed: 0.5, green: 0.9, blue: 0.6, alpha: 1),
    ]

    private static func cells(_ image: CGImage?, colors: [NSColor] = partyColors, configure: (CAEmitterCell, Int) -> Void) -> [CAEmitterCell] {
        colors.enumerated().map { index, color in
            let cell = CAEmitterCell()
            cell.contents = image
            cell.color = color.cgColor
            configure(cell, index)
            return cell
        }
    }

    private static func confettiCells() -> [CAEmitterCell] {
        let rect = particle(width: 9, height: 5) { NSBezierPath(roundedRect: $0, xRadius: 1, yRadius: 1) }
        let dot = particle(width: 9, height: 9) { NSBezierPath(ovalIn: $0) }
        return cells(nil) { cell, index in
            cell.contents = index % 2 == 1 ? dot : rect
            cell.birthRate = 7
            cell.lifetime = 2.6
            cell.lifetimeRange = 0.8
            cell.velocity = 70
            cell.velocityRange = 35
            cell.emissionRange = .pi * 2
            cell.yAcceleration = -55
            cell.spin = 3
            cell.spinRange = 4
            cell.scale = 0.7
            cell.scaleRange = 0.35
            cell.alphaSpeed = -0.35
        }
    }

    private static func sparkleCells() -> [CAEmitterCell] {
        let star = particle(width: 12, height: 12) { rect in
            let path = NSBezierPath()
            let c = CGPoint(x: rect.midX, y: rect.midY)
            for step in 0..<8 {
                let angle = CGFloat(step) * .pi / 4
                let radius = step % 2 == 0 ? rect.width / 2 : rect.width / 6
                let point = CGPoint(x: c.x + cos(angle) * radius, y: c.y + sin(angle) * radius)
                step == 0 ? path.move(to: point) : path.line(to: point)
            }
            path.close()
            return path
        }
        let gold = [NSColor(calibratedRed: 1.0, green: 0.88, blue: 0.4, alpha: 1), NSColor.white, NSColor(calibratedRed: 1.0, green: 0.7, blue: 0.85, alpha: 1)]
        return cells(star, colors: gold) { cell, _ in
            cell.birthRate = 9
            cell.lifetime = 0.9
            cell.lifetimeRange = 0.3
            cell.velocity = 45
            cell.velocityRange = 25
            cell.emissionRange = .pi * 2
            cell.scale = 0.8
            cell.scaleRange = 0.4
            cell.scaleSpeed = -0.6
            cell.spin = 2
            cell.alphaSpeed = -1.0
        }
    }

    private static func balloonCells() -> [CAEmitterCell] {
        let balloon = particle(width: 16, height: 24) { rect in
            let path = NSBezierPath(ovalIn: CGRect(x: 0, y: 7, width: rect.width, height: 17))
            path.move(to: CGPoint(x: rect.midX, y: 8))
            path.line(to: CGPoint(x: rect.midX - 2.5, y: 0))
            path.line(to: CGPoint(x: rect.midX + 2.5, y: 0))
            path.close()
            return path
        }
        return cells(balloon) { cell, _ in
            cell.birthRate = 1.1
            cell.lifetime = 4
            cell.lifetimeRange = 1
            cell.velocity = 80
            cell.velocityRange = 25
            cell.emissionRange = 0.35
            cell.spin = 0.15
            cell.spinRange = 0.3
            cell.scale = 1
            cell.scaleRange = 0.25
            cell.alphaSpeed = -0.2
        }
    }

    private static func sprinkleCells() -> [CAEmitterCell] {
        let stick = particle(width: 3, height: 9) { NSBezierPath(roundedRect: $0, xRadius: 1.5, yRadius: 1.5) }
        return cells(stick) { cell, _ in
            cell.birthRate = 6
            cell.lifetime = 2.4
            cell.lifetimeRange = 0.6
            cell.velocity = 55
            cell.velocityRange = 25
            cell.emissionRange = 0.5
            cell.yAcceleration = -45
            cell.spin = 3
            cell.spinRange = 3
            cell.scale = 0.9
            cell.scaleRange = 0.3
            cell.alphaSpeed = -0.3
        }
    }

    /// Shared with the satellite windows (choice chips, close mark) via
    /// WindowFading so the whole card — bubble and its buttons — dissolves
    /// as one visual unit instead of the card fading first and the buttons
    /// popping away separately afterward.
    static let fadeOutDuration: TimeInterval = 0.32

    func fadeOut(completion: @escaping () -> Void) {
        // A pure opacity fade read as a flat "cut" rather than the message
        // actually leaving — pairing it with a small shrink toward the
        // card's own center (an easeIn curve, so it starts at full speed
        // and settles rather than drifting off at a constant rate) gives
        // it the same "dismissing" feel as the close (x) button already
        // implies visually, instead of just vanishing in place.
        if let layer {
            // AppKit anchors a layer-backed view's layer at its frame
            // origin (0, 0), not its center, by default — scaling the
            // transform without correcting this shrinks toward the
            // bottom-left corner instead of dissolving in place. This view
            // is never reused after fading out, so permanently recentering
            // the anchor here has no other effect.
            let bounds = layer.frame
            layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            let shrink = CABasicAnimation(keyPath: "transform")
            shrink.fromValue = layer.transform
            shrink.toValue = CATransform3DConcat(layer.transform, CATransform3DMakeScale(0.94, 0.94, 1))
            shrink.duration = Self.fadeOutDuration
            shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
            shrink.fillMode = .forwards
            shrink.isRemovedOnCompletion = false
            layer.add(shrink, forKey: "fadeOutShrink")
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Self.fadeOutDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        }, completionHandler: completion)
    }

    /// Cross-fades the label to a new string — used when a check-in choice
    /// is tapped, swapping the question for a reply in place without
    /// resizing the card. Reply pools are written to stay roughly as short
    /// as the questions they follow, same convention as every other message
    /// pool in this app, since this does not re-run the height calculation
    /// from init — a much longer reply would overflow the reserved box.
    func revealReply(_ text: String) {
        // A choice can be tapped before the typing-dots-to-text reveal
        // (scheduled 0.9s after fadeIn) has run yet. dotsContainer sits on
        // top of the label in z-order, so without this, the reply text
        // gets set correctly underneath but stays hidden behind the still-
        // pulsing dots until that unrelated timer catches up — reading as
        // if the click did nothing (or the message "vanished") for up to
        // 0.9s. Marking didRevealText here makes that scheduled reveal a
        // no-op, and removing dotsContainer immediately guarantees the
        // reply is visible the moment this fade-in completes.
        didRevealText = true
        dotsContainer.removeFromSuperview()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            label.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.placeText(text)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                self.label.animator().alphaValue = 1
            }
        })
    }
}
