import AppKit

/// The controls (or zero-tap animation) for one check-in card, shared by
/// ScreenOverlay and DockedOverlay so their behavior can't drift apart.
enum CheckInControls {
    /// How long a reply stays up after a pick, so it can actually be read.
    static let replyHold: TimeInterval = 2.5

    /// - Parameters:
    ///   - engaged: the user has started answering — the caller must stop
    ///     its resting timeout from pulling the card away mid-answer.
    ///   - leave: ends the visit; called once the reply has been readable.
    /// - Returns: the interactive windows the caller owns (empty for the
    ///   zero-tap styles).
    static func present(
        _ checkIn: CheckInContent,
        bubble: BubbleView,
        butterfly: ButterflyView,
        frame: (Int) -> CGRect,
        record: @escaping (_ style: String, _ choice: String) -> Void = { CheckInStore.record(style: $0, choice: $1) },
        engaged: @escaping () -> Void,
        leave: @escaping () -> Void
    ) -> [NSPanel] {
        // Only the first answer counts: it is what gets logged and replied to.
        var didAnswer = false
        func answer(_ choice: String) -> Bool {
            guard !didAnswer else { return false }
            didAnswer = true
            engaged()
            record(checkIn.style.rawValue, choice)
            DispatchQueue.main.asyncAfter(deadline: .now() + replyHold) { leave() }
            return true
        }

        switch checkIn.style {
        case .energySlider:
            let slider = EnergySliderWindow(frame: frame(0)) { stage in
                engaged()
                let choice = checkIn.choices[stage]
                bubble.setLiveText(CheckInContent.energyText(for: choice, reply: choice.replies.randomElement() ?? choice.replies[0]))
            } onCommit: { fraction in
                _ = answer("\(Int((fraction * 100).rounded()))")
            }
            return [slider]
        case .breatheWithMe:
            butterfly.setFlutterRate(0.35)
            bubble.startBreathing {
                butterfly.setFlutterRate(1.0)
                bubble.setLiveText(CheckInContent.randomBreathingClosingLine())
            }
            return []
        case .eyeRestReset:
            let countdownPhrase = CheckInContent.randomEyeRestCountdownPhrase()
            bubble.startCountdownRing(seconds: CheckInContent.eyeRestSeconds) { remaining in
                bubble.setLiveText("\(countdownPhrase) \(remaining)")
            } completion: {
                bubble.setLiveText(CheckInContent.randomEyeRestClosingLine())
            }
            return []
        case .blinkBreak:
            bubble.startBlinkBreak {
                bubble.setLiveText(CheckInContent.randomBlinkBreakClosingLine())
            }
            return []
        case .moodPicker, .smilePrompt, .favoriteColor, .gratitudeTap, .pickAWord:
            return checkIn.choices.enumerated().map { index, choice in
                ChoiceButtonWindow(frame: frame(index), title: choice.label, style: ChoiceButtonWindow.style(for: checkIn.style), dismissesOnClick: false, feedback: ChoiceButtonWindow.feedback(for: checkIn.style)) {
                    guard answer(choice.label) else { return }
                    bubble.revealReply(choice.replies.randomElement() ?? choice.replies[0])
                }
            }
        }
    }
}
