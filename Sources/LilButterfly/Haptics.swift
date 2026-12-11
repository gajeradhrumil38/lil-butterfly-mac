import AppKit

/// A light trackpad tap. Only felt while a finger is resting on a Force Touch
/// trackpad, so it accompanies things the user is doing or watching.
enum Haptics {
    static func tap() {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }
}
