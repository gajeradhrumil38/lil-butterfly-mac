import AppKit

/// The controls (or zero-tap animation) for one check-in card, shared by
/// ScreenOverlay and DockedOverlay so their behavior can't drift apart.
enum CheckInControls {
    /// - Parameters:
    ///   - engaged: the user has started answering, or the animation has
    ///     finished — the caller must stop its resting timeout, since `leave`
    ///     now decides when the card goes.
    ///   - leave: ends the visit; called once the last line has been readable.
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
        func leaveAfterReading(_ text: String) {
            engaged()
            DispatchQueue.main.asyncAfter(deadline: .now() + CheckInContent.readingHold(for: text)) { leave() }
        }
        func finish(with line: String) {
            bubble.setLiveText(line)
            leaveAfterReading(line)
        }
        // Only the first answer counts: it is what gets logged and replied to.
        var didAnswer = false
        func answer(_ choice: String, reply: String) -> Bool {
            guard !didAnswer else { return false }
            didAnswer = true
            if !checkIn.style.isScheduled { record(checkIn.style.rawValue, choice) }
            leaveAfterReading(reply)
            return true
        }

        switch checkIn.style {
        case .energySlider:
            var shown: String?
            func show(_ stage: Int) -> String {
                let choice = checkIn.choices[stage]
                let text = CheckInContent.energyText(for: choice, reply: choice.replies.randomElement() ?? choice.replies[0])
                bubble.setLiveText(text)
                shown = text
                return text
            }
            let slider = EnergySliderWindow(frame: frame(0)) { stage in
                engaged()
                _ = show(stage)
            } onCommit: { fraction in
                // A click on the thumb without moving it still gets a reply.
                let reply = shown ?? show(CheckInContent.energyStageIndex(for: fraction))
                _ = answer("\(Int((fraction * 100).rounded()))", reply: reply)
            }
            return [slider]
        case .breatheWithMe:
            butterfly.setFlutterRate(0.35)
            bubble.startBreathing {
                butterfly.setFlutterRate(1.0)
                finish(with: checkIn.closingLine ?? CheckInContent.randomBreathingClosingLine())
            }
            return []
        case .eyeRestReset:
            let countdownPhrase = checkIn.countdownPhrase ?? CheckInContent.randomEyeRestCountdownPhrase()
            bubble.startCountdownRing(seconds: CheckInContent.eyeRestSeconds) { remaining in
                bubble.setLiveText("\(countdownPhrase) \(remaining)")
            } completion: {
                finish(with: checkIn.closingLine ?? CheckInContent.randomEyeRestClosingLine())
            }
            return []
        case .blinkBreak:
            bubble.startBlinkBreak {
                finish(with: checkIn.closingLine ?? CheckInContent.randomBlinkBreakClosingLine())
            }
            return []
        case .elevenEleven:
            let choice = checkIn.choices[0]
            var button: ChoiceButtonWindow?
            button = ChoiceButtonWindow(frame: frame(0), title: choice.label, style: ChoiceButtonWindow.style(for: checkIn.style), dismissesOnClick: false, feedback: ChoiceButtonWindow.feedback(for: checkIn.style)) {
                let reply = choice.replies.randomElement() ?? choice.replies[0]
                guard answer(choice.label, reply: reply) else { return }
                bubble.revealReply(reply)
                bubble.gatherWish { butterfly.carryWish() }
                // The button has done its job: it goes, leaving the words.
                button?.fadeOutAndOrderOut(duration: 0.45)
            }
            return button.map { [$0] } ?? []
        case .moodPicker, .smilePrompt, .favoriteColor, .gratitudeTap, .pickAWord, .birthdayWish, .birthdayGift:
            return checkIn.choices.enumerated().map { index, choice in
                ChoiceButtonWindow(frame: frame(index), title: choice.label, style: ChoiceButtonWindow.style(for: checkIn.style), dismissesOnClick: false, feedback: ChoiceButtonWindow.feedback(for: checkIn.style)) {
                    let reply = choice.replies.randomElement() ?? choice.replies[0]
                    guard answer(choice.label, reply: reply) else { return }
                    bubble.revealReply(reply)
                    if let reaction = BubbleView.Reaction.forBirthday(style: checkIn.style, label: choice.label) {
                        bubble.react(reaction, grand: BirthdayReminder.daysUntil(from: Date()) == 0)
                    }
                }
            }
        }
    }
}
