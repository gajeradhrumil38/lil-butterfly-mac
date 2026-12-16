import XCTest
import AppKit
@testable import Butterfly

final class RegressionTests: XCTestCase {

    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("butterfly-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func visiblePanels() -> Set<ObjectIdentifier> {
        Set(NSApplication.shared.windows.filter { $0 is NSPanel && $0.isVisible }.map(ObjectIdentifier.init))
    }

    // MARK: - Cards

    func testEveryReplyFitsInsideItsCard() throws {
        for style in CheckInStyle.allCases {
            // Several draws: the opening question is random.
            for _ in 0..<20 {
                let content = CheckInContent.make(style: style)
                let labels = style.needsSingleReservedStrip ? [""] : content.choices.map(\.label)
                let bubble = BubbleView(message: content.question, choiceLabels: labels, checkInStyle: style, alternateTexts: content.possibleTexts)
                let text = try XCTUnwrap(bubble.subviews.compactMap { $0 as? NSTextView }.first)
                for reply in content.possibleTexts {
                    bubble.setLiveText(reply)
                    let needed = text.layoutManager!.usedRect(for: text.textContainer!).height
                    XCTAssertLessThanOrEqual(needed, text.frame.height + 1, "\(style): \(reply)")
                    XCTAssertTrue(bubble.bounds.contains(text.frame), "\(style): \(reply)")
                    XCTAssertFalse(text.frame.intersects(bubble.choiceFrame(at: 0)), "\(style): \(reply)")
                }
            }
        }
    }

    func testEyeRestCardOutlastsItsCountdown() {
        XCTAssertGreaterThan(CheckInStyle.eyeRestReset.minimumRestingSeconds, Double(CheckInContent.eyeRestSeconds) + 1)
    }

    func testOnlyTheFirstAnswerIsRecordedAndItHoldsTheCard() {
        let content = CheckInContent.make(style: .moodPicker)
        let bubble = BubbleView(message: content.question, choiceLabels: content.choices.map(\.label), checkInStyle: content.style, alternateTexts: content.possibleTexts)
        var recorded: [String] = []
        var engagedCount = 0
        let windows = CheckInControls.present(
            content, bubble: bubble, butterfly: ButterflyView(center: .zero, pinnedAssetIndex: 0),
            frame: { NSRect(x: 100 + 40 * $0, y: 100, width: 36, height: 32) },
            record: { _, choice in recorded.append(choice) },
            engaged: { engagedCount += 1 }, leave: {}
        )
        defer { windows.forEach { $0.orderOut(nil) } }
        let buttons = windows.compactMap { $0.contentView?.subviews.first as? NSButton }
        XCTAssertEqual(buttons.count, content.choices.count)

        buttons[0].performClick(nil)
        buttons[1].performClick(nil)

        XCTAssertEqual(recorded, [content.choices[0].label])
        XCTAssertEqual(engagedCount, 1)
    }

    func testStoppingAnOverlayMidFlightLeavesNoStrayButtons() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let before = visiblePanels()
        let overlay = ScreenOverlay(screen: screen)
        overlay.visit(message: "hello", pinnedAssetIndex: 0)
        overlay.stop() // what a display change or mode switch does
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        XCTAssertTrue(visiblePanels().subtracting(before).isEmpty)
    }

    // MARK: - Docked butterfly

    func testDragDistanceIsMeasuredOnScreenWhileTheHandleWindowMoves() throws {
        var lastDY: CGFloat = 0
        let window = DockedButterflyHandleWindow(frame: NSRect(x: 200, y: 200, width: 40, height: 40), onDrag: { _, dy in lastDY = dy }, onDragEnd: {}, onClick: {})
        defer { window.orderOut(nil) }
        let view = try XCTUnwrap(window.contentView)
        func event(_ type: NSEvent.EventType, y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: 10, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }

        view.mouseDown(with: event(.leftMouseDown, y: 10))
        view.mouseDragged(with: event(.leftMouseDragged, y: 30)) // mouse up 20
        XCTAssertEqual(lastDY, 20)
        window.setFrameOrigin(NSPoint(x: 200, y: 220))            // overlay follows
        view.mouseDragged(with: event(.leftMouseDragged, y: 20)) // mouse up 30 in total
        XCTAssertEqual(lastDY, 30)
    }

    func testParkedButterflyPicksUpASizeChange() throws {
        let overlay = DockedOverlay(screen: try XCTUnwrap(NSScreen.screens.first), edge: .right, positionFraction: 0.5)
        defer { overlay.stop() }
        overlay.parkNow(pinnedAssetIndex: 0, displayWidth: 36)
        let small = try XCTUnwrap(overlay.butterfly).frame
        overlay.applyAppearance(pinnedAssetIndex: 0, displayWidth: 86)
        let large = try XCTUnwrap(overlay.butterfly).frame
        XCTAssertGreaterThan(large.width, small.width * 2)
        XCTAssertEqual(large.midY, small.midY, accuracy: 1)
    }

    func testFollowedWindowIsConvertedIntoTheDockScreen() {
        let size = CGSize(width: 1440, height: 900)
        // Docked screen to the right of another display.
        let onScreen = DockedOverlay.localCorner(of: CGRect(x: 2000, y: 100, width: 600, height: 400), screenOrigin: CGPoint(x: 1920, y: 0), screenSize: size)
        XCTAssertEqual(onScreen, CGPoint(x: 680, y: 500))
        // A window on the other display must not push the butterfly out of sight.
        let elsewhere = DockedOverlay.localCorner(of: CGRect(x: 0, y: 0, width: 800, height: 600), screenOrigin: CGPoint(x: 1920, y: 0), screenSize: size)
        XCTAssertEqual(elsewhere, CGPoint(x: 20, y: 600))
    }

    // MARK: - Config

    func testUnreadableConfigIsKeptNotOverwritten() throws {
        let file = try tempDir().appendingPathComponent("config.json")
        let typo = Data("{ \"minMinutes\": 5, }}".utf8)
        try typo.write(to: file)
        _ = ConfigStore.load(from: file)
        XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("broken")), typo)
    }

    func testHandEditedValuesCannotCrashOrSpam() throws {
        var config = Config.default
        config.minMinutes = 90
        config.maxMinutes = 45          // inverted range traps Double.random
        config.customIntervalSeconds = 0
        config.restingSeconds = -1
        let file = try tempDir().appendingPathComponent("config.json")
        ConfigStore.save(config, to: file)

        var loaded = ConfigStore.load(from: file)
        XCTAssertGreaterThanOrEqual(loaded.maxMinutes, loaded.minMinutes)
        XCTAssertGreaterThanOrEqual(loaded.randomIntervalSeconds(), 10)
        XCTAssertGreaterThanOrEqual(loaded.restingSeconds, 2)
        loaded.customIntervalSeconds = nil
        XCTAssertEqual(loaded.randomIntervalSeconds(), 90 * 60)
    }

    // MARK: - Activity

    func testSleepCountsAsABreak() {
        let tracker = ActivityTracker()
        var now = Date()
        for _ in 0..<10 {
            tracker.tick(now: now, idle: 0)
            now += 20
        }
        XCTAssertGreaterThan(tracker.continuousActiveSeconds, 0)
        // Eight hours asleep, then a keypress wakes the Mac.
        tracker.tick(now: now + 8 * 3600, idle: 0)
        XCTAssertLessThanOrEqual(tracker.continuousActiveSeconds, 20)
    }

    // MARK: - Updating

    private func runShell(_ command: String) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", command]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func testFailedInstallKeepsTheOldAppAndReportsFailure() throws {
        let dir = try tempDir()
        let installed = dir.appendingPathComponent("It's Butterfly.app")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: installed.appendingPathComponent("version"))

        let status = try runShell(SelfUpdater.installCommand(source: dir.appendingPathComponent("missing").path, destination: installed.path))

        XCTAssertNotEqual(status, 0)
        XCTAssertEqual(try String(contentsOf: installed.appendingPathComponent("version"), encoding: .utf8), "old")
    }

    func testSuccessfulInstallReplacesTheOldApp() throws {
        let dir = try tempDir()
        let installed = dir.appendingPathComponent("It's Butterfly.app")
        let source = dir.appendingPathComponent("new.app")
        for (url, name) in [(installed, "stale"), (source, "fresh")] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data().write(to: url.appendingPathComponent(name))
        }

        let status = try runShell(SelfUpdater.installCommand(source: source.path, destination: installed.path))

        XCTAssertEqual(status, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: installed.path), ["fresh"])
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)), ["It's Butterfly.app", "new.app"])
    }

    func testOnlyAButterflyAppIsAccepted() throws {
        XCTAssertFalse(SelfUpdater.isButterflyApp(try tempDir()))
    }

    private func fakeApp(version: String) throws -> URL {
        let app = try tempDir().appendingPathComponent("Butterfly.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: macOS.appendingPathComponent("Butterfly").path, contents: Data(), attributes: [.posixPermissions: 0o755])
        let info = ["CFBundleIdentifier": "com.kavii.butterfly", "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    func testAnAppIsOnlyAcceptedAtOrAboveTheAdvertisedVersion() throws {
        let app = try fakeApp(version: "1.0.10")
        XCTAssertTrue(SelfUpdater.isButterflyApp(app, atLeast: "1.0.10"))
        XCTAssertTrue(SelfUpdater.isButterflyApp(app, atLeast: "1.0.9"))
        XCTAssertFalse(SelfUpdater.isButterflyApp(app, atLeast: "1.0.11"))
    }

    func testVersionsCompareByNumberNotByText() {
        XCTAssertTrue(UpdateChecker.isNewer("1.0.41", than: "1.0.9"))
        XCTAssertFalse(UpdateChecker.isNewer("1.0.40", than: "1.0.40"))
        XCTAssertFalse(UpdateChecker.isNewer("1.0.39", than: "1.0.40"))
        XCTAssertTrue(UpdateChecker.isNewer("1.1", than: "1.0.40"))
    }

    func testReplyStaysAsLongAsItTakesToRead() {
        let short = CheckInContent.readingHold(for: "Steady is underrated.")
        let long = CheckInContent.readingHold(for: "That sounds like a lot right now — it's okay to feel stretched thin.")
        XCTAssertLessThan(short, 2.5)
        XCTAssertGreaterThan(long, 4)
        XCTAssertEqual(CheckInContent.readingHold(for: "Nice"), 2.0)
        XCTAssertEqual(CheckInContent.readingHold(for: String(repeating: "word ", count: 60)), 5.0)
        XCTAssertEqual(CheckInContent.readingHold(for: "⚡  Fully charged"), CheckInContent.readingHold(for: "Fully charged"))
    }

    func testOnlyAMainVersionChangeEarnsACard() {
        XCTAssertFalse(UpdateChecker.isMainUpdate("1.1.2", from: "1.1.1"))
        XCTAssertTrue(UpdateChecker.isMainUpdate("1.2.0", from: "1.1.9"))
        XCTAssertTrue(UpdateChecker.isMainUpdate("2.0.0", from: "1.9.0"))
        XCTAssertFalse(UpdateChecker.isMainUpdate("1.1.0", from: "1.2.0"))
        XCTAssertEqual(UpdateChecker.series(of: "1.2.7"), "1.2")
    }

    func testWakeIsCountedOnce() {
        var greeting = WakeGreeting()
        let start = Date()
        greeting.sleep(at: start)
        greeting.sleep(at: start + 600) // the system sleeping after the display
        XCTAssertEqual(greeting.wake(at: start + 3600), 3600)
        XCTAssertNil(greeting.wake(at: start + 3601), "the second wake notification is ignored")

    }

    private func clock(day: Int, hour: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: 30))!
    }

    func testHoursForTodayReplaceEveryDayHoursUntilTheyEnd() {
        var config = Config.default // every day 10 PM – 10 AM
        config.quietHoursEnabled = false
        config.setQuietHours(start: 0, end: 8, todayOnly: true, now: clock(day: 10, hour: 15))

        XCTAssertTrue(config.quietHoursEnabled)
        XCTAssertFalse(config.isQuietHour(at: clock(day: 10, hour: 23)), "tonight starts later than usual")
        XCTAssertTrue(config.isQuietHour(at: clock(day: 11, hour: 2)))
        XCTAssertTrue(config.isQuietHour(at: clock(day: 11, hour: 9)), "after it ends, every-day hours are back")
        XCTAssertTrue(config.isQuietHour(at: clock(day: 11, hour: 23)))
        XCTAssertNil(config.activeQuietOverride(at: clock(day: 11, hour: 9)))
    }

    func testEveryDayHoursPersistAndClearTodaysHours() throws {
        var config = Config.default
        config.setQuietHours(start: 13, end: 15, todayOnly: true)
        let file = try tempDir().appendingPathComponent("config.json")
        ConfigStore.save(config, to: file)
        XCTAssertEqual(ConfigStore.load(from: file).quietOverride?.start, 13)

        config.setQuietHours(start: 23, end: 7, todayOnly: false)
        XCTAssertNil(config.quietOverride)
        XCTAssertEqual(config.quietHoursStart, 23)
    }

    func testHoursReadAsAmAndPm() {
        XCTAssertEqual(QuietHoursView.formatted(hour: 0), "12 AM")
        XCTAssertEqual(QuietHoursView.formatted(hour: 12), "12 PM")
        XCTAssertEqual(QuietHoursView.formatted(from: 22, to: 7), "10 PM – 7 AM")
    }

    /// Asks the window server which window a click at `point` would reach.
    private func receivesClick(_ window: NSWindow, at point: NSPoint) -> Bool {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == window.windowNumber
    }

    func testSeeThroughPartsOfButtonsDoNotPassClicksBehind() {
        let close = BubbleCloseWindow(frame: NSRect(x: 300, y: 300, width: 52, height: 52)) {}
        defer { close.orderOut(nil) }
        XCTAssertTrue(receivesClick(close, at: NSPoint(x: 304, y: 304)), "padding around the close mark")

        let chip = ChoiceButtonWindow(frame: NSRect(x: 500, y: 300, width: 50, height: 32), title: "😄", style: .plainChip, dismissesOnClick: false) {}
        defer { chip.orderOut(nil) }
        XCTAssertTrue(receivesClick(chip, at: NSPoint(x: 503, y: 303)), "beside the emoji")

        let shield = CardShieldWindow(frame: NSRect(x: 700, y: 300, width: 200, height: 80))
        defer { shield.orderOut(nil) }
        XCTAssertTrue(receivesClick(shield, at: NSPoint(x: 705, y: 305)), "an empty part of the card")
    }

    func testCardsStayBelowTheNotch() {
        // A tall card beside a butterfly resting near the top of a notched screen.
        let y = BubbleView.clampedY(890, height: 120, screenHeight: 982, topSafeInset: 32)
        XCTAssertEqual(y + 120, 982 - 32 - 8)
        XCTAssertEqual(BubbleView.clampedY(400, height: 120, screenHeight: 982, topSafeInset: 32), 400)
        XCTAssertEqual(BubbleView.clampedY(-50, height: 120, screenHeight: 982, topSafeInset: 0), 8)
    }

    func testShowingAgainFliesAndReadsTheSameWay() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let first = ScreenOverlay(screen: screen)
        let second = ScreenOverlay(screen: screen)
        defer { first.stop(); second.stop() }
        let flown = try XCTUnwrap(first.visit(message: "Hi", withCompanion: true))
        let again = second.visit(message: "Hi", withCompanion: true, motion: flown)
        XCTAssertEqual(again, flown)

        for style in CheckInStyle.allCases {
            let card = CheckInContent.make(style: style).settled()
            let repeated = card.settled()
            XCTAssertEqual(repeated.closingLine, card.closingLine)
            XCTAssertEqual(repeated.countdownPhrase, card.countdownPhrase)
            XCTAssertEqual(repeated.choices.map(\.replies), card.choices.map(\.replies))
            XCTAssertTrue(card.choices.allSatisfy { $0.replies.count == 1 })
        }
    }

    func testDockedVisitShownAgainKeepsItsMovement() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let overlay = DockedOverlay(screen: screen, edge: .right, positionFraction: 0.5)
        defer { overlay.stop() }
        let wanted = DockedMotion(venture: CGPoint(x: 400, y: 300), assetIndex: 3)
        XCTAssertEqual(overlay.visit(message: "Hi", pinnedAssetIndex: nil, displayWidth: 56, restingSeconds: 1, motion: wanted), wanted)
    }

    func testMissedUpdateCardComesBackDailyThreeTimesAtMost() {
        var reminder = UpdateReminder()
        let start = Date()
        let day = UpdateReminder.gap
        XCTAssertTrue(reminder.isDue(for: "1.4", now: start))
        reminder.markShown("1.4", now: start)
        XCTAssertFalse(reminder.isDue(for: "1.4", now: start + day - 60))
        XCTAssertTrue(reminder.isDue(for: "1.4", now: start + day))
        reminder.markShown("1.4", now: start + day)
        reminder.markShown("1.4", now: start + 2 * day)
        XCTAssertFalse(reminder.isDue(for: "1.4", now: start + 30 * day))
        // The next main update starts its own count.
        XCTAssertTrue(reminder.isDue(for: "1.5", now: start + 2 * day))
        reminder.markShown("1.5", now: start + 2 * day)
        XCTAssertEqual(reminder.shows, 1)
    }

    private func utcDay(_ y: Int, _ m: Int, _ d: Int) -> (Date, Calendar) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return (calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!, calendar)
    }

    func testBirthdayCountdownCountsMonthsAndDays() {
        let (now, calendar) = utcDay(2026, 12, 11)
        let left = BirthdayReminder.countdown(from: now, calendar: calendar)
        XCTAssertEqual(left.months, 8)
        XCTAssertEqual(left.days, 23)
        XCTAssertEqual(BirthdayReminder.message(now: now, calendar: calendar, variant: 0), "Hey! 8 months, 23 days until your birthday 🎂")
        let (day, _) = utcDay(2027, 9, 3)
        XCTAssertTrue(BirthdayReminder.message(now: day, calendar: calendar).hasPrefix("Happy birthday"))
        let (after, _) = utcDay(2027, 9, 4)
        XCTAssertGreaterThan(BirthdayReminder.daysUntil(from: after, calendar: calendar), 360)
    }

    func testBirthdayPacerCountsOnlyTimeAtTheScreenAndRerollsDaily() {
        let (now, calendar) = utcDay(2026, 12, 11)
        var pacer = BirthdayPacer()
        let roll: () -> TimeInterval = { 100 }
        // Away: nothing counts, however long.
        for _ in 0..<50 { XCTAssertFalse(pacer.tick(now: now, present: false, elapsed: 30, lastShownAt: nil, calendar: calendar, rollThreshold: roll)) }
        // Present: due once 100 s of presence has passed (4th tick of 30 s).
        XCTAssertFalse(pacer.tick(now: now, present: true, elapsed: 30, lastShownAt: nil, calendar: calendar, rollThreshold: roll))
        XCTAssertFalse(pacer.tick(now: now, present: true, elapsed: 30, lastShownAt: nil, calendar: calendar, rollThreshold: roll))
        XCTAssertFalse(pacer.tick(now: now, present: true, elapsed: 30, lastShownAt: nil, calendar: calendar, rollThreshold: roll))
        XCTAssertTrue(pacer.tick(now: now, present: true, elapsed: 30, lastShownAt: nil, calendar: calendar, rollThreshold: roll))
        // Already shown today: never again.
        XCTAssertFalse(pacer.tick(now: now, present: true, elapsed: 30, lastShownAt: now, calendar: calendar, rollThreshold: roll))
        // Next day starts over.
        // Saved and restored, progress included.
        let restored = try? JSONDecoder().decode(BirthdayPacer.self, from: JSONEncoder().encode(pacer))
        XCTAssertEqual(restored, pacer)
        // On the birthday itself two minutes is enough, whatever was rolled.
        var big = BirthdayPacer()
        let huge: () -> TimeInterval = { 3000 }
        for _ in 0..<3 { XCTAssertFalse(big.tick(now: now, present: true, elapsed: 30, lastShownAt: nil, onTheDay: true, calendar: calendar, rollThreshold: huge)) }
        XCTAssertTrue(big.tick(now: now, present: true, elapsed: 30, lastShownAt: nil, onTheDay: true, calendar: calendar, rollThreshold: huge))
        let tomorrow = now.addingTimeInterval(86400)
        XCTAssertFalse(pacer.tick(now: tomorrow, present: true, elapsed: 30, lastShownAt: nil, calendar: calendar, rollThreshold: roll))
    }

    func testTwentyBirthdayLinesAllDifferentAndRoundRobin() {
        let (now, calendar) = utcDay(2026, 12, 11)
        XCTAssertEqual(BirthdayReminder.headlines.count, 20)
        let lines = (0..<20).map { BirthdayReminder.message(now: now, calendar: calendar, variant: $0) }
        XCTAssertEqual(Set(lines).count, 20)
        XCTAssertTrue(lines.allSatisfy { $0.contains("8 months, 23 days") })
        var cycle = BirthdayReminder.VariantCycle()
        var previous: Int?
        for _ in 0..<3 {
            let round = (0..<20).map { _ in cycle.take() }
            XCTAssertEqual(Set(round).count, 20)
            XCTAssertNotEqual(round.first, previous)
            previous = round.last
        }
    }

    func testCelebrationCardBuildsAndStartsItsConfetti() {
        let card = BubbleView(message: "Hey! 8 months until your birthday 🎂", illustration: .kind(.cake), celebrates: true)
        card.fadeIn()
        let hasConfetti = card.layer?.sublayers?.contains { $0 is CAEmitterLayer } ?? false
        XCTAssertEqual(hasConfetti, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func testBirthdayCardsPickByDistanceAndAreNeverLogged() {
        let (far, calendar) = utcDay(2026, 12, 11)
        XCTAssertEqual(BirthdayReminder.pickKind(now: far, roll: 0.5, calendar: calendar), .countdown)
        XCTAssertEqual(BirthdayReminder.pickKind(now: far, roll: 0.8, calendar: calendar), .wish)
        XCTAssertEqual(BirthdayReminder.pickKind(now: far, roll: 0.95, calendar: calendar), .gift)
        let (near, _) = utcDay(2027, 8, 20)
        XCTAssertEqual(BirthdayReminder.pickKind(now: near, roll: 0.5, calendar: calendar), .wish)
        let (day, _) = utcDay(2027, 9, 3)
        XCTAssertEqual(BirthdayReminder.pickKind(now: day, roll: 0.0, calendar: calendar), .wish)

        for _ in 0..<50 { XCTAssertFalse(CheckInContent.random().style.isBirthday) }

        var logged: [String] = []
        let card = CheckInContent.birthdayGift()
        let bubble = BubbleView(message: card.question, choiceLabels: card.choices.map(\.label), checkInStyle: .birthdayGift, alternateTexts: card.possibleTexts)
        let windows = CheckInControls.present(card, bubble: bubble, butterfly: ButterflyView(center: .zero, pinnedAssetIndex: 0), frame: { bubble.choiceFrame(at: $0) }, record: { logged.append($1) }, engaged: {}, leave: {})
        defer { windows.forEach { $0.orderOut(nil) } }
        XCTAssertEqual(windows.count, 3)
        (windows[1].contentView?.subviews.first as? NSButton)?.performClick(nil)
        XCTAssertTrue(logged.isEmpty)
    }

    func testEachBirthdayReactionStartsItsShow() {
        let card = BubbleView(message: "Hi", illustration: .kind(.cake))
        for reaction: BubbleView.Reaction in [.blowOut, .sparkles, .balloons, .sprinkles] {
            card.react(reaction, grand: true)
        }
        let shows = card.layer?.sublayers?.filter { $0 is CAEmitterLayer }.count ?? 0
        XCTAssertEqual(shows > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        XCTAssertEqual(BubbleView.Reaction.forBirthday(style: .birthdayGift, label: "🎈"), .balloons)
    }

    func testHelloNeedsABreakAndHasAGap() {
        var greeting = WakeGreeting()
        let start = Date()
        XCTAssertFalse(greeting.shouldSmile(after: 30, at: start), "a quick lid flick is not a break")
        XCTAssertTrue(greeting.shouldSmile(after: 3 * 60, at: start))
        greeting.markSmiled(at: start)
        XCTAssertFalse(greeting.shouldSmile(after: 3 * 60, at: start + 10 * 60))
        XCTAssertTrue(greeting.shouldSmile(after: 3 * 60, at: start + 16 * 60))
    }

    func testWelcomeWordingFollowsTimeOfDayAndBreakLength() {
        let short = WakeGreeting.pool(away: 40 * 60, hour: 9)
        XCTAssertTrue(short.contains("Good morning 🌅"))
        XCTAssertFalse(short.contains { $0.contains("hours") })
        let long = WakeGreeting.pool(away: 3 * 3600, hour: 20)
        XCTAssertTrue(long.contains("Good evening 🦋"))
        XCTAssertTrue(long.contains("Back after 3 hours — water first?"))
        XCTAssertFalse(WakeGreeting.pool(away: 40 * 60, hour: 14).contains("Good morning 🌅"))
    }

    func testOneHelloPerWakeWarmerAfterALongBreak() {
        for _ in 0..<100 {
            XCTAssertTrue(WakeGreeting.smilePool.contains(WakeGreeting.hello(away: 5 * 60, hour: 10)))
            let long = WakeGreeting.hello(away: 2 * 3600, hour: 10)
            XCTAssertFalse(WakeGreeting.smilePool.contains(long))
        }
        XCTAssertTrue(WakeGreeting.returnPool.contains("Hi Founder, happy to see you again 🦋"))
        var last: String?
        for _ in 0..<100 {
            let next = WakeGreeting.hello(away: 2 * 3600, hour: 20, last: last)
            XCTAssertNotEqual(next, last)
            last = next
        }
    }

    func testWakeWaitsUntilTheMacIsReadyAndGivesUpWhenSlept() {
        var queue: [() -> Void] = []
        var ready = false
        var fired = 0
        ReadinessWait.run(isReady: { ready }, isStillWanted: { true }, schedule: { _, work in queue.append(work) }, then: { fired += 1 })
        XCTAssertEqual(fired, 0)
        queue.removeFirst()()
        XCTAssertEqual(fired, 0)
        ready = true
        queue.removeFirst()()
        XCTAssertEqual(fired, 1)
        XCTAssertTrue(queue.isEmpty)

        var wanted = true
        ready = false
        ReadinessWait.run(isReady: { ready }, isStillWanted: { wanted }, schedule: { _, work in queue.append(work) }, then: { fired += 1 })
        wanted = false
        ready = true
        queue.removeFirst()()
        XCTAssertEqual(fired, 1, "a newer sleep cancels the old wait")
    }

    func testSmileVariationsNeverRepeatBackToBack() {
        XCTAssertTrue(WakeGreeting.smilePool.contains("Hi Kavii 🦋"))
        var last: String?
        for _ in 0..<200 {
            let next = WakeGreeting.smile(last: last)
            XCTAssertNotEqual(next, last)
            last = next
        }
    }
}

final class BirthdayPacerRangeTests: XCTestCase {
    func testAnyDayWithThreeMinutesAtTheScreenGetsTheReminder() {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        for _ in 0..<500 {
            var pacer = BirthdayPacer()
            var shown = false
            for _ in 0..<6 { shown = pacer.tick(now: now, present: true, elapsed: 30, lastShownAt: nil, calendar: calendar) || shown }
            XCTAssertTrue(shown)
        }
    }
}

final class FlightPlanTests: XCTestCase {
    private let from = CGPoint(x: -60, y: 400)
    private let to = CGPoint(x: 420, y: 520)

    func testEveryStyleLandsExactlyAndStaysFinite() {
        for style in FlightStyle.allCases {
            for arriving in [true, false] {
                for calm in [false, true] {
                    let plan = FlightPlan.make(from: from, to: to, style: style, seed: 42, arriving: arriving, calm: calm)
                    XCTAssertEqual(plan.steps.first?.point.x ?? 0, from.x, accuracy: 0.001)
                    XCTAssertEqual(plan.steps.last?.point, to)
                    XCTAssertEqual(plan.steps.last?.tilt, 0)
                    for step in plan.steps {
                        XCTAssertTrue(step.point.x.isFinite && step.point.y.isFinite)
                        XCTAssertLessThanOrEqual(abs(step.tilt), 0.35 + 1e-9)
                        XCTAssertTrue((0.8...1.0).contains(step.scale))
                    }
                }
            }
        }
    }

    func testSameSeedFliesTheSameAndDifferentSeedsDiffer() {
        let a = FlightPlan.make(from: from, to: to, style: .swoop, seed: 7, arriving: true)
        let b = FlightPlan.make(from: from, to: to, style: .swoop, seed: 7, arriving: true)
        let c = FlightPlan.make(from: from, to: to, style: .swoop, seed: 8, arriving: true)
        XCTAssertEqual(a.steps, b.steps)
        XCTAssertNotEqual(a.steps, c.steps)
    }

    func testCalmFlightNeverOvershootsAndStaysShallow() {
        let calm = FlightPlan.make(from: from, to: to, style: .loop, seed: 3, arriving: true, calm: true)
        let along = { (p: CGPoint) in (p.x - self.from.x) / (self.to.x - self.from.x) }
        XCTAssertTrue(calm.steps.allSatisfy { along($0.point) <= 1.001 })
        XCTAssertTrue(calm.steps.allSatisfy { $0.scale == 1 })
    }

    func testLandingSettlesWithOnlyASmallOvershoot() {
        let plan = FlightPlan.make(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 500, y: 0), style: .glide, seed: 5, arriving: true)
        let furthest = plan.steps.map(\.point.x).max() ?? 0
        XCTAssertGreaterThan(furthest, 500)
        XCTAssertLessThan(furthest, 525)
    }

    func testEveryHoverStartsAndEndsAtZeroAndStaysSmall() {
        for style in HoverStyle.allCases {
            let plan = HoverPlan.make(style)
            XCTAssertEqual(plan.offsets.first?.x ?? 1, 0, accuracy: 1e-6)
            XCTAssertEqual(plan.offsets.first?.y ?? 1, 0, accuracy: 1e-6)
            XCTAssertEqual(plan.offsets.last, plan.offsets.first)
            XCTAssertTrue(plan.offsets.allSatisfy { abs($0.x) <= 20 && abs($0.y) <= 20 })
            XCTAssertGreaterThan(HoverPlan.make(style, speed: 2).duration, 0)
            XCTAssertLessThan(HoverPlan.make(style, speed: 2).duration, plan.duration)
        }
    }

    func testLittleOneVisitReplaysTheSameWay() throws {
        let overlay = ScreenOverlay(screen: try XCTUnwrap(NSScreen.main))
        let first = try XCTUnwrap(overlay.visit(message: "Hi", pinnedAssetIndex: nil, displayWidth: 56, restingSeconds: 1, littleOne: true))
        XCTAssertNotNil(first.littleOneAssetIndex)
        let second = ScreenOverlay(screen: try XCTUnwrap(NSScreen.main))
        XCTAssertEqual(second.visit(message: "Hi", pinnedAssetIndex: nil, displayWidth: 56, restingSeconds: 1, motion: first), first)
    }
}

final class HoverHandoffTests: XCTestCase {
    func testStoppingTheHoverKeepsTheButterflyWhereItIs() {
        let butterfly = ButterflyView(center: CGPoint(x: 300, y: 300), pinnedAssetIndex: 0)
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        host.wantsLayer = true
        host.addSubview(butterfly)
        let before = butterfly.centerPosition
        butterfly.startHover(style: .figureEight)
        butterfly.stopHover()
        // Never further than the hover itself can reach, and never non-finite.
        XCTAssertLessThanOrEqual(abs(butterfly.centerPosition.x - before.x), 20)
        XCTAssertLessThanOrEqual(abs(butterfly.centerPosition.y - before.y), 20)
        XCTAssertTrue(butterfly.centerPosition.x.isFinite && butterfly.centerPosition.y.isFinite)
    }
}

final class FlightPaceTests: XCTestCase {
    func testNoFlightRushesOrRollsTooFast() {
        let from = CGPoint(x: -60, y: 300), to = CGPoint(x: 700, y: 420)
        let length = hypot(to.x - from.x, to.y - from.y)
        for style in FlightStyle.allCases {
            for arriving in [true, false] {
                for seed in UInt64(1)...40 {
                    let plan = FlightPlan.make(from: from, to: to, style: style, seed: seed, arriving: arriving)
                    let average = length / CGFloat(plan.steps.count - 1)
                    var fastest: CGFloat = 0
                    for pair in zip(plan.steps, plan.steps.dropFirst()) {
                        fastest = max(fastest, hypot(pair.1.point.x - pair.0.point.x, pair.1.point.y - pair.0.point.y))
                    }
                    XCTAssertLessThan(fastest, average * 2.4, "\(style) \(arriving ? "in" : "out") seed \(seed)")
                }
            }
        }
    }

    func testShortHopsNeverLoop() {
        let short = FlightPlan.make(from: .zero, to: CGPoint(x: 200, y: 0), style: .loop, seed: 9, arriving: true)
        let swoop = FlightPlan.make(from: .zero, to: CGPoint(x: 200, y: 0), style: .swoop, seed: 9, arriving: true)
        XCTAssertEqual(short.steps, swoop.steps)
    }
}

final class LateNightGreetingTests: XCTestCase {
    func testNoGoodEveningAtNight() {
        for hour in [21, 22, 23, 0, 3] {
            XCTAssertFalse(WakeGreeting.pool(away: 3600, hour: hour).contains { $0.contains("evening") || $0.contains("Evening") }, "hour \(hour)")
        }
        XCTAssertTrue(WakeGreeting.pool(away: 3600, hour: 18).contains("Good evening 🦋"))
    }
}

final class BirthdayOnceADayTests: XCTestCase {
    func testMidnightDoesNotAllowASecondCard() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        func due(_ now: Date, shown: Date) -> Bool {
            var pacer = BirthdayPacer()
            return (0..<6).reduce(false) { found, _ in
                pacer.tick(now: now, present: true, elapsed: 30, lastShownAt: shown, calendar: calendar) || found
            }
        }
        XCTAssertFalse(due(at(16, 0, 4), shown: at(15, 23, 57)))   // the double seen for real
        XCTAssertFalse(due(at(16, 5, 1), shown: at(16, 4, 55)))    // across 5 AM
        XCTAssertFalse(due(at(16, 23), shown: at(16, 9)))          // same day
        XCTAssertTrue(due(at(16, 9), shown: at(15, 23, 57)))       // next morning
    }
}

final class ElevenElevenTests: XCTestCase {
    func testOfferedOnlyInItsMinuteOnceAndNeverRolledAtRandom() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: hour, minute: minute, second: second))!
        }
        XCTAssertTrue(ElevenEleven.isDue(now: at(11, 11), lastShown: nil, calendar: calendar))
        XCTAssertTrue(ElevenEleven.isDue(now: at(23, 11, 59), lastShown: at(11, 11), calendar: calendar))
        XCTAssertFalse(ElevenEleven.isDue(now: at(11, 11, 30), lastShown: at(11, 11), calendar: calendar))
        XCTAssertFalse(ElevenEleven.isDue(now: at(11, 12), lastShown: nil, calendar: calendar))
        XCTAssertTrue(ElevenEleven.isClose(at(11, 9), calendar: calendar))
        XCTAssertFalse(ElevenEleven.isClose(at(11, 8), calendar: calendar))
        XCTAssertFalse(ElevenEleven.isClose(at(11, 12), calendar: calendar))
        for _ in 0..<300 { XCTAssertNotEqual(CheckInContent.random().style, .elevenEleven) }
    }
}
