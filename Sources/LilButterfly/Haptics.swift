import AppKit

/// Light trackpad taps. Only felt while a finger is resting on a Force Touch
/// trackpad, so they accompany things the user is doing or watching.
enum Haptics {
    /// The pointer arrived on something clickable.
    static func hover() { perform(.alignment) }
    /// A slider moved to its next step.
    static func step() { perform(.levelChange) }
    /// Something was chosen or finished.
    static func tap() { perform(.generic) }

    private static func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}
