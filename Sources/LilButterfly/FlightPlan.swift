import CoreGraphics
import Foundation

/// A small repeatable random source: the same seed always gives the same
/// numbers, so "Show Last Again" can fly a visit exactly as it flew before.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The shape of one flight.
enum FlightStyle: String, CaseIterable {
    /// One wide, graceful arc.
    case swoop
    /// An arc with a small loop on the way.
    case loop
    /// A long, lazy S-curve.
    case glide
}

/// How it holds position next to a message.
enum HoverStyle: String, CaseIterable {
    case circle, figureEight, bob, dart
}

/// The points of one flight, from `from` to `to`, as centers: where it is,
/// how far it leans into the turn, and how big it looks (a touch smaller
/// when far away). Pure maths, so it can be tested without a screen.
struct FlightPlan {
    struct Step: Equatable {
        var point: CGPoint
        var tilt: CGFloat
        var scale: CGFloat
    }

    let steps: [Step]

    /// `arriving` slows toward the landing spot and settles with a tiny
    /// overshoot; leaving starts slow and picks up speed. `calm` (Reduce
    /// Motion) is one gentle, shallow curve with no loop and no overshoot.
    static func make(from: CGPoint, to: CGPoint, style: FlightStyle, seed: UInt64, arriving: Bool, calm: Bool = false, segments: Int = 60) -> FlightPlan {
        var rng = SeededRandom(seed: seed)
        let dx = to.x - from.x
        let dy = to.y - from.y
        let length = max(sqrt(dx * dx + dy * dy), 1)
        let dir = CGPoint(x: dx / length, y: dy / length)
        let perp = CGPoint(x: -dir.y, y: dir.x)

        let side: CGFloat = Bool.random(using: &rng) ? 1 : -1
        let arc = length * CGFloat.random(in: 0.08...0.2, using: &rng) * (calm ? 0.35 : 1)
        // A loop is a roll in the air: wide and unhurried (a full turn takes
        // two fifths of the flight), and only on flights long enough to
        // carry it; a short hop just swoops.
        let loopRadius = min(CGFloat.random(in: 34...46, using: &rng), length * 0.12)
        let loopStart = CGFloat.random(in: 0.2...0.3, using: &rng)
        let loopSpan: CGFloat = 0.45
        let phase = CGFloat.random(in: 0...(2 * .pi), using: &rng)
        let style: FlightStyle = calm ? .glide : (style == .loop && length < 300 ? .swoop : style)

        func progress(_ t: CGFloat) -> CGFloat {
            if arriving {
                // Eases in from the edge and glides to a stop: half a
                // gentle slow-down, half a soft start, so it never bursts
                // in. Then a small settle past the spot and back.
                let smooth = t * t * (3 - 2 * t)
                let base = 0.5 * (1 - pow(1 - t, 3)) + 0.5 * smooth
                if calm || t < 0.7 { return base }
                return base + 0.06 * sin(.pi * (t - 0.7) / 0.3)
            }
            // Leaving: gather speed gently, never rush at the end.
            let smooth = t * t * (3 - 2 * t)
            return 0.5 * t * t + 0.5 * smooth
        }

        var points: [CGPoint] = []
        var laterals: [CGFloat] = []
        for i in 0...segments {
            let t = CGFloat(i) / CGFloat(segments)
            let envelope = sin(t * .pi)
            let wobble = sin(t * .pi * 2.5 + phase) * (calm ? 2 : 5) * envelope
            var lateral: CGFloat
            var along: CGFloat = 0
            switch style {
            case .swoop:
                lateral = side * arc * envelope + wobble
            case .glide:
                lateral = side * arc * 0.55 * sin(t * 2 * .pi) * envelope + wobble * 0.8
            case .loop:
                lateral = side * arc * 0.6 * envelope + wobble * 0.5
                if t >= loopStart, t <= loopStart + loopSpan {
                    let theta = 2 * .pi * (t - loopStart) / loopSpan
                    along = loopRadius * sin(theta)
                    lateral += side * loopRadius * (1 - cos(theta))
                }
            }
            let p = progress(t)
            points.append(CGPoint(
                x: from.x + dir.x * (length * p + along) + perp.x * lateral,
                y: from.y + dir.y * (length * p + along) + perp.y * lateral
            ))
            laterals.append(lateral)
        }
        points[segments] = to

        var steps: [Step] = []
        for i in 0...segments {
            let t = CGFloat(i) / CGFloat(segments)
            let before = laterals[max(i - 1, 0)]
            let after = laterals[min(i + 1, segments)]
            let bank = max(-0.35, min(0.35, -(after - before) * 0.04))
            let scale: CGFloat = calm ? 1 : (arriving ? 0.85 + 0.15 * min(t * 1.4, 1) : 1 - 0.15 * t)
            let atEnd = i == segments
            steps.append(Step(point: points[i], tilt: atEnd ? 0 : bank, scale: atEnd ? (arriving || calm ? 1 : scale) : scale))
        }
        return FlightPlan(steps: steps)
    }
}

/// A closed loop of small offsets (starting and ending at zero, so it begins
/// without a jump) for holding position next to a message.
struct HoverPlan {
    let offsets: [CGPoint]
    let duration: CFTimeInterval

    static func make(_ style: HoverStyle, scale: CGFloat = 1, speed: Double = 1) -> HoverPlan {
        let segments = style == .dart ? 96 : 48
        var offsets: [CGPoint] = []
        for i in 0...segments {
            let u = CGFloat(i) / CGFloat(segments)
            let theta = u * 2 * .pi
            let offset: CGPoint
            switch style {
            case .circle:
                offset = CGPoint(x: 5 * sin(theta), y: 8 * (1 - cos(theta)))
            case .figureEight:
                offset = CGPoint(x: 9 * sin(theta), y: 10 * sin(theta) * cos(theta))
            case .bob:
                offset = CGPoint(x: 2 * sin(2 * theta), y: 6 * sin(theta))
            case .dart:
                let bump = exp(-pow((u - 0.6) / 0.04, 2))
                offset = CGPoint(x: 3 * sin(theta) + 14 * bump, y: 3 * sin(theta) + 6 * bump)
            }
            offsets.append(CGPoint(x: offset.x * scale, y: offset.y * scale))
        }
        offsets[segments] = offsets[0]
        let base: CFTimeInterval
        switch style {
        case .circle: base = 3.2
        case .figureEight: base = 4.0
        case .bob: base = 2.2
        case .dart: base = 6.5
        }
        return HoverPlan(offsets: offsets, duration: base / max(speed, 0.1))
    }
}
