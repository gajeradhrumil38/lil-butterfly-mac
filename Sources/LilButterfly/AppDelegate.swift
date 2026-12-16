import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var overlays: [ScreenOverlay] = []
    private var dockedOverlay: DockedOverlay?
    private var kaviiRevealOverlay: KaviiRevealOverlay?
    private var welcomeOverlay: WelcomeOverlay?
    private var config: Config = ConfigStore.load()
    private var scheduleTimer: Timer?
    private var nextFireDate: Date?
    private var lastVisit: LastVisit?
    /// Where the twenty birthday lines stand, kept across launches so the
    /// round carries on instead of starting over.
    private var birthdayCycle: BirthdayReminder.VariantCycle {
        get {
            UserDefaults.standard.data(forKey: "birthdayVariants")
                .flatMap { try? JSONDecoder().decode(BirthdayReminder.VariantCycle.self, from: $0) } ?? BirthdayReminder.VariantCycle()
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "birthdayVariants") }
    }

    private var birthdayLastShown: Date? {
        get { UserDefaults.standard.object(forKey: "birthdayLastShown") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "birthdayLastShown") }
    }
    private let meetingCalendar = MeetingCalendar()
    private let activityTracker = ActivityTracker()
    private var meetingReminderTimer: Timer?
    private var remindedMeetingID: String?
    private var latestRelease: GitHubRelease?
    private var isUpdating = false
    /// How often the current main update's card has been shown, kept across
    /// restarts.
    private var updateReminder: UpdateReminder {
        get {
            UserDefaults.standard.data(forKey: "updateReminder")
                .flatMap { try? JSONDecoder().decode(UpdateReminder.self, from: $0) } ?? UpdateReminder()
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "updateReminder") }
    }

    private func markUpdateShown(_ release: GitHubRelease) {
        updateReminder.markShown(UpdateChecker.series(of: release.version))
    }

    /// The release that still deserves a card. Small fixes never do: they
    /// show only as the menu bar dot and the menu's Update item.
    private var unannouncedMainUpdate: GitHubRelease? {
        guard let release = latestRelease,
              UpdateChecker.isMainUpdate(release.version, from: installedVersion),
              updateReminder.isDue(for: UpdateChecker.series(of: release.version))
        else { return nil }
        return release
    }

    private var wakeGreeting = WakeGreeting()
    private var settlingUntil = Date.distantPast
    private var wakeID = 0
    private var updateCheckTimer: Timer?
    private lazy var updateChecker = UpdateChecker(currentVersion: installedVersion)
    private lazy var selfUpdater = SelfUpdater()
    private lazy var regularStatusIcon = makeStatusIcon(updateAvailable: false)
    private lazy var updateStatusIcon = makeStatusIcon(updateAvailable: true)

    func applicationDidFinishLaunching(_ notification: Notification) {
        quitOlderCopies()
        activityTracker.start()
        rebuildOverlays()
        NotificationCenter.default.addObserver(self, selector: #selector(rebuildOverlays), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        configureStatusIcon(updateAvailable: false)
        let menu = NSMenu(); menu.delegate = self; statusItem.menu = menu
        rebuildMenu(menu); scheduleNext(); startBirthdayWatcher(); updateMeetingReminderTimer()
        checkForUpdates(showResult: false)
        startPeriodicUpdateChecks()
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            workspace.addObserver(self, selector: #selector(macWentToSleep), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(self, selector: #selector(macWokeUp), name: name, object: nil)
        }
        announceUpdateIfJustInstalled()
        // A dedicated centered moment — a ring of butterflies bringing the
        // message, not an ordinary edge-in roaming visit — rather than
        // routing through fireVisit's quiet-hours/pause gating, since this
        // first impression is meant to always play, guaranteed, exactly
        // once per install.
        if !config.hasStarted, let screen = preferredScreen {
            welcomeOverlay = WelcomeOverlay(screen: screen)
            welcomeOverlay?.show(message: Self.welcomeMessage, pinnedAssetIndex: config.pinnedAssetIndex)
            config.hasStarted = true
            ConfigStore.save(config)
        }
    }

    @objc private func rebuildOverlays() {
        overlays.forEach { $0.stop() }
        overlays.removeAll()
        dockedOverlay?.stop()
        dockedOverlay = nil
        if config.mode == "docked" || config.mode == "window" {
            if let main = preferredScreen {
                // Configs saved before top/bottom docking was removed can
                // still have one of those on disk — fall back to right
                // rather than letting a stale value dock somewhere the
                // menu no longer offers.
                var edge = ScreenEdge(rawValue: config.dockEdge) ?? .right
                if edge != .left && edge != .right {
                    edge = .right
                    config.dockEdge = edge.rawValue
                    ConfigStore.save(config)
                }
                let docked = DockedOverlay(
                    screen: main,
                    edge: edge,
                    positionFraction: config.dockPositionFraction
                )
                docked.onPositionChanged = { [weak self] fraction in
                    guard let self else { return }
                    self.config.dockPositionFraction = fraction
                    ConfigStore.save(self.config)
                }
                docked.setFollowsActiveWindow(config.mode == "window")
                docked.parkNow(pinnedAssetIndex: config.pinnedAssetIndex, displayWidth: ButterflySize.width(forIndex: config.butterflySizeIndex)); dockedOverlay = docked
            }
        } else {
            overlays = NSScreen.screens.map { ScreenOverlay(screen: $0) }
        }
    }

    private func scheduleNext() {
        scheduleTimer?.invalidate()
        let delay = config.randomIntervalSeconds(); nextFireDate = Date().addingTimeInterval(delay)
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in self?.attemptScheduledVisit() }
    }

    /// A scheduled visit (unlike a manual "Show Butterfly Now") only makes
    /// sense if someone's actually there to see it — showing a message to
    /// an empty desk, or one that's gone stale by the time the user is
    /// back, isn't caring, it's just wasted. Recheck shortly instead of
    /// firing blind or giving up on this cycle entirely; there's no retry
    /// cap since however long the user's away, this just waits them out.
    private func attemptScheduledVisit() {
        guard !activityTracker.isIdle else {
            nextFireDate = Date().addingTimeInterval(30)
            scheduleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in self?.attemptScheduledVisit() }
            return
        }
        // Right after waking the Mac the overdue timer fires at once, which
        // put a break reminder on top of the hello. Just woken, still
        // locked or settling means: start a fresh interval instead.
        guard isReadyToBeSeen, Date() >= settlingUntil,
              Date().timeIntervalSince(lastWakeAt) > WakeGreeting.settleDelay + 15 else {
            scheduleNext()
            return
        }
        // 11:11 is one of the reminders: a random one due just before it
        // steps aside rather than covering it.
        if config.elevenElevenEnabled, ElevenEleven.isClose(Date()) {
            scheduleNext()
            return
        }
        _ = fireVisit()
        scheduleNext()
    }

    private var lastWakeAt = Date.distantPast

    /// Shown once, in place of the usual random pool, on the very first
    /// visit after a fresh install — a proper introduction rather than
    /// whatever the dice happened to land on.
    private static let welcomeMessage = "Hi there — just a gentle reminder to pause sometimes. I know you're hardworking and dedicated, but you deserve rest too. Made with a lot of care, just for you 🦋"

    @discardableResult
    private func fireVisit(manualOverride: Bool = false, forcedCheckIn: CheckInContent? = nil, forceCompanionVisit: Bool = false, forceLittleOne: Bool = false, announcement: String? = nil) -> Bool {
        guard manualOverride || !config.paused else { return false }
        guard manualOverride || !config.suppressDuringMeetings ||
                (!MeetingDetector.isMeetingAppActive && !meetingCalendar.isVideoMeetingActive()) else { return false }

        // Not a separate, immediate notification — just folded into
        // whichever visit was about to happen anyway (scheduled or manual),
        // once per newly-detected version, so it stays quiet and low-key
        // rather than interrupting on its own.
        // In quiet hours a scheduled visit gets gentle mode only (the last
        // branch): no update card, check-in or activity nudge.
        let gentleOnly = !manualOverride && announcement == nil && config.isQuietHour()
        let pendingUpdate = gentleOnly || announcement != nil ? nil : unannouncedMainUpdate
        let message: String
        var onTapped: (() -> Void)?
        var actionTitle: String?
        var checkIn: CheckInContent?
        // A button needs real time to notice and aim for, not the few
        // seconds a one-line message normally gets — longer than whatever
        // the user configured, specifically for this message.
        var restingSeconds = config.restingSeconds
        // Set only when a check-in below was chosen for an activity
        // reason rather than the plain random roll — marked "shown" after
        // the dispatched check further down, same as the update reminder,
        // so a failed dispatch (no available overlay) doesn't burn it.
        var markActivityNudgeShown: (() -> Void)?
        var companionVisit = false
        var celebrates = false
        if let announcement {
            message = announcement
            restingSeconds = max(config.restingSeconds, 14)
        } else if let forcedCheckIn {
            checkIn = forcedCheckIn
            message = forcedCheckIn.question
            restingSeconds = max(config.restingSeconds, 14)
        } else if let pendingUpdate {
            message = "A new Butterfly (v\(pendingUpdate.version)) is ready."
            actionTitle = "Update Now"
            onTapped = { [weak self] in self?.startSelfUpdate(release: pendingUpdate) }
            restingSeconds = max(config.restingSeconds, 14)
        } else if !gentleOnly && activityTracker.continuousActiveSeconds >= ActivityTracker.longSessionThreshold
                    && !activityTracker.hasShownLongSessionNudgeThisSession {
            // A real uninterrupted multi-hour stretch gets the stronger,
            // zero-tap reset rather than competing with the plain random
            // check-in roll — earned by actual screen time, not chance.
            let content = CheckInContent.make(style: .breatheWithMe)
            checkIn = content
            message = content.question
            restingSeconds = max(config.restingSeconds, 14)
            markActivityNudgeShown = { [weak self] in self?.activityTracker.markLongSessionNudgeShown() }
        } else if !gentleOnly && activityTracker.secondsSinceLastEyeRestPrompt >= activityTracker.currentEyeRestInterval {
            // The eye-rest check-in fires from real continuous screen time
            // (tracked by ActivityTracker — every 2 hours normally,
            // tightening to 1 hour after 3 unbroken hours and 40 minutes
            // after 5; see currentEyeRestInterval), not a flat random
            // chance. Its opener mentions how long the user's actually
            // been at it once that's over an hour. The break it paces is
            // still the real 20 seconds the 20-20-20 rule calls for.
            let content = CheckInContent.eyeRestReset(activeSeconds: activityTracker.continuousActiveSeconds)
            checkIn = content
            message = content.question
            restingSeconds = max(config.restingSeconds, 14)
            markActivityNudgeShown = { [weak self] in self?.activityTracker.markEyeRestShown() }
        } else if !gentleOnly && activityTracker.secondsSinceLastBlinkBreak >= ActivityTracker.blinkBreakInterval {
            // A different, much lower-friction ask than the 20-20-20
            // reset — screens cut blink rate the whole time you're
            // looking at one (a dry-eye/tear-film problem the 20-20-20
            // break doesn't touch), so this runs on its own, shorter
            // cadence rather than waiting for the same 2-hour trigger.
            let content = CheckInContent.make(style: .blinkBreak)
            checkIn = content
            message = content.question
            restingSeconds = max(config.restingSeconds, 10)
            markActivityNudgeShown = { [weak self] in self?.activityTracker.markBlinkBreakShown() }
        } else if !gentleOnly && config.mode == "roaming" && (forceCompanionVisit || (config.isCompanionVisitEligible() && Double.random(in: 0..<1) < (1.0 / 15.0))) {
            // A rare surprise, not a schedule: eligible again roughly a
            // week after the last one (see Config.isCompanionVisitEligible),
            // but only actually happens on about 1 in 15 eligible visits
            // after that, so the exact moment still feels unplanned rather
            // than landing the instant a week is up. Docked mode skips
            // this — DockedButterflyHandleWindow's drag/click handling has
            // no notion of a second butterfly, and this is purely a
            // roaming-visit delight, not worth the added complexity there.
            message = Self.companionVisitMessages.randomElement()!
            companionVisit = true
            restingSeconds = max(config.restingSeconds, 8)
        } else if !gentleOnly && Double.random(in: 0..<1) < (1.0 / 12.0) {
            // Rare, occasional — folded into a visit that was going to
            // happen anyway (scheduled or manual), same as the update
            // reminder, never a separate interruption. The update reminder
            // above always wins when both are pending — it's guaranteed-
            // once-per-version and functional; a check-in is discretionary
            // and can simply wait for the next eligible visit.
            let content = CheckInContent.random()
            checkIn = content
            message = content.question
            restingSeconds = max(config.restingSeconds, 14)
        } else {
            // Quiet hours are gentle mode, not a hard stop: randomMessage
            // returns nil most of the time during that window instead (see
            // its doc comment), so a scheduled cycle can land here and
            // legitimately decide to stay silent.
            guard let randomMessage = config.randomMessage(manualOverride: manualOverride) else { return false }
            message = randomMessage
        }

        if let checkIn {
            restingSeconds = max(restingSeconds, checkIn.style.minimumRestingSeconds)
        }

        var visit = LastVisit(
            message: message,
            checkIn: checkIn?.settled(),
            restingSeconds: restingSeconds,
            displayWidth: ButterflySize.width(forIndex: config.butterflySizeIndex),
            withCompanion: companionVisit,
            littleOne: forceLittleOne ? true : nil,
            celebrates: celebrates
        )
        let dispatched = dispatch(&visit, actionTitle: actionTitle, onTapped: onTapped)
        // An update card is a one-off request, not a message to keep.
        if dispatched, pendingUpdate == nil { lastVisit = visit }

        // Only marked "shown" once actually dispatched — a failed attempt
        // (no available overlay) shouldn't burn the one-time chance to
        // surface this version's reminder.
        if dispatched, let pendingUpdate {
            markUpdateShown(pendingUpdate)
        }
        if dispatched {
            markActivityNudgeShown?()
        }
        if dispatched, companionVisit, !forceCompanionVisit {
            config.lastCompanionVisitDate = Date()
            ConfigStore.save(config)
        }
        return dispatched
    }

    /// Sends a visit to whichever overlay the movement mode uses, and notes
    /// on `visit` where and how it flew.
    private func dispatch(_ visit: inout LastVisit, actionTitle: String? = nil, onTapped: (() -> Void)? = nil, replaying: Bool = false) -> Bool {
        if config.mode == "docked" || config.mode == "window" {
            guard let motion = dockedOverlay?.visit(message: visit.message, pinnedAssetIndex: config.pinnedAssetIndex, displayWidth: visit.displayWidth, restingSeconds: visit.restingSeconds, actionTitle: actionTitle, onTapped: onTapped, checkIn: visit.checkIn, motion: visit.docked, recordsAnswer: !replaying, celebrates: visit.celebrates) else { return false }
            visit.docked = motion
            lastCardShownAt = Date()
            return true
        }
        let sameScreen = visit.screenIndex.flatMap { overlays.indices.contains($0) && overlays[$0].isAvailable ? $0 : nil }
        guard let index = sameScreen ?? overlays.indices.filter({ overlays[$0].isAvailable }).randomElement(),
              let motion = overlays[index].visit(message: visit.message, pinnedAssetIndex: config.pinnedAssetIndex, displayWidth: visit.displayWidth, restingSeconds: visit.restingSeconds, actionTitle: actionTitle, onTapped: onTapped, checkIn: visit.checkIn, withCompanion: visit.withCompanion, littleOne: visit.littleOne, motion: visit.roaming, recordsAnswer: !replaying, celebrates: visit.celebrates)
        else { return false }
        visit.screenIndex = index
        visit.roaming = motion
        lastCardShownAt = Date()
        return true
    }

    // MARK: Birthday — its own schedule, apart from the regular visits

    private var birthdayPacer = BirthdayPacer.load()
    private var birthdayTimer: Timer?
    /// When any card last appeared (regular, wake hello, update, birthday).
    private var lastCardShownAt = Date.distantPast
    private static let birthdayTick: TimeInterval = 30

    /// Checks every 30 s, but only counts the time someone is really at the
    /// screen: display awake, unlocked, input in the last 3 minutes, not
    /// paused, not quiet hours, not in a meeting. Each day it picks a
    /// random amount of such time (1 to 3 minutes, saved across restarts) and shows the
    /// reminder when it is used up — so it lands at an unpredictable moment
    /// of an actual working session, never while the Mac sits idle or just
    /// woke, and never twice in a day
    /// (a day starting at 5 AM, see `BirthdayPacer`).
    private func startBirthdayWatcher() {
        birthdayTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: Self.birthdayTick, repeats: true) { [weak self] _ in self?.birthdayTick() }
        RunLoop.main.add(timer, forMode: .common)
        birthdayTimer = timer
    }

    private func birthdayTick() {
        let now = Date()
        if offerElevenEleven(now: now) { return }
        let present = now >= settlingUntil && canSmile
            && activityTracker.idleSeconds < BirthdayPacer.presentIdleLimit
        let due = birthdayPacer.tick(now: now, present: present, elapsed: Self.birthdayTick, lastShownAt: birthdayLastShown,
                                     onTheDay: BirthdayReminder.daysUntil(from: now) == 0)
        if present { birthdayPacer.save() }
        guard due else { return }
        // Stay clear of everything else: nothing on any screen right now, no
        // card in the last two minutes (wake hello, update, regular), and
        // the next regular visit not about to start.
        guard !anyVisitInProgress,
              now.timeIntervalSince(lastCardShownAt) > 120,
              nextFireDate.map({ $0.timeIntervalSince(now) > 150 }) ?? true else { return }
        showBirthday(kind: nil, scheduled: true)
    }

    private var elevenElevenLastShown: Date?

    /// Counts as one of the random reminders: the random timer starts over.
    private func offerElevenEleven(now: Date) -> Bool {
        guard config.elevenElevenEnabled, ElevenEleven.isDue(now: now, lastShown: elevenElevenLastShown),
              now >= settlingUntil, canSmile, activityTracker.idleSeconds < BirthdayPacer.presentIdleLimit,
              !anyVisitInProgress else { return false }
        let content = CheckInContent.elevenEleven()
        var visit = LastVisit(
            message: content.question, checkIn: content.settled(),
            restingSeconds: max(config.restingSeconds, content.style.minimumRestingSeconds),
            displayWidth: ButterflySize.width(forIndex: config.butterflySizeIndex))
        guard dispatch(&visit) else { return false }
        lastVisit = visit
        elevenElevenLastShown = now
        scheduleNext()
        return true
    }

    private var anyVisitInProgress: Bool {
        overlays.contains { !$0.isAvailable } || (dockedOverlay.map { !$0.isAvailable } ?? false)
    }

    @discardableResult
    private func showBirthday(kind: BirthdayReminder.Kind?, scheduled: Bool) -> Bool {
        let now = Date()
        var cycle = birthdayCycle
        let variant = scheduled ? cycle.take() : Int.random(in: 0..<BirthdayReminder.headlines.count)
        var message: String
        var checkIn: CheckInContent?
        var celebrates = false
        switch kind ?? BirthdayReminder.pickKind(now: now, roll: .random(in: 0..<1)) {
        case .countdown:
            message = BirthdayReminder.message(now: now, variant: variant)
            celebrates = true
        case .wish:
            let content = CheckInContent.birthdayWish(now: now, variant: variant)
            checkIn = content
            message = content.question
        case .gift:
            let content = CheckInContent.birthdayGift(now: now, variant: variant)
            checkIn = content
            message = content.question
        }
        var visit = LastVisit(
            message: message,
            checkIn: checkIn?.settled(),
            restingSeconds: max(config.restingSeconds, 10, checkIn?.style.minimumRestingSeconds ?? 0),
            displayWidth: ButterflySize.width(forIndex: config.butterflySizeIndex),
            celebrates: celebrates
        )
        // Only a card that really appeared uses up the day and the line.
        guard dispatch(&visit) else { return false }
        lastVisit = visit
        if scheduled {
            birthdayLastShown = now
            birthdayCycle = cycle
        }
        return true
    }

    /// The last visit again: same butterfly, flight and words, held long
    /// enough to take a screenshot. Close (×) still ends it early.
    @objc private func showLastAgainTapped() {
        guard var visit = lastVisit else { return }
        visit.restingSeconds = max(visit.restingSeconds, 14)
        _ = dispatch(&visit, replaying: true)
    }

    /// Flavor text for the rare "a friend came along" visit — a second
    /// butterfly arrives alongside the first purely for delight, no new
    /// interaction, so these lean into the surprise itself rather than
    /// carrying any particular advice.
    private static let companionVisitMessages = [
        "A friend came to say hi too 🦋🦋",
        "Look who tagged along today",
        "Brought company this time",
        "Two of us stopped by today",
    ]

    func menuNeedsUpdate(_ menu: NSMenu) { rebuildMenu(menu) }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let version = isDevBuild ? "dev build" : "v\(installedVersion)"
        let headerItem = NSMenuItem(title: "Butterfly · \(version)", action: nil, keyEquivalent: "")
        headerItem.image = regularStatusIcon
        menu.addItem(headerItem)
        menu.addItem(.separator())

        let countdown: String
        if config.paused { countdown = "Paused" }
        else if config.isQuietHour() { countdown = "Quiet time" }
        else if let nextFireDate { countdown = "Next · ~\(IntervalSliderView.formatted(max(0, nextFireDate.timeIntervalSinceNow)))" }
        else { countdown = "Ready" }
        let countdownItem = NSMenuItem(title: countdown, action: nil, keyEquivalent: "")
        countdownItem.image = symbolImage("clock")
        countdownItem.isEnabled = false
        menu.addItem(countdownItem)

        if isUpdating {
            let updatingItem = NSMenuItem(title: "Updating…", action: nil, keyEquivalent: "")
            updatingItem.image = symbolImage("arrow.down.circle.fill")
            updatingItem.isEnabled = false
            menu.addItem(updatingItem)
        } else if let latestRelease {
            addItem(to: menu, title: "Update · v\(latestRelease.version)", action: #selector(updateTapped), symbol: "arrow.down.circle.fill")
        } else {
            addItem(to: menu, title: "Check for Updates…", action: #selector(checkForUpdatesTapped), symbol: "arrow.triangle.2.circlepath")
        }
        addItem(to: menu, title: "Show Butterfly", action: #selector(showNowTapped), symbol: "sparkles")
        let againItem = addItem(to: menu, title: "Show Last Again", action: #selector(showLastAgainTapped), symbol: "arrow.counterclockwise")
        // An item without an action is drawn disabled.
        if lastVisit == nil { againItem.action = nil }

        // Everything here is a QA/preview tool, not a feature a regular
        // user needs day to day — tucked into one submenu instead of
        // sitting at the top level, where "Show Butterfly (with a
        // Friend)" and a whole check-in test list previously crowded out
        // the handful of items people actually use often.
        let testMenu = NSMenu(title: "Test")
        testMenu.minimumWidth = 250
        addItem(to: testMenu, title: "Show Butterfly (with a Friend)", action: #selector(showCompanionVisitTapped), symbol: "sparkles")
        addItem(to: testMenu, title: "Show Butterfly (with a Little One)", action: #selector(showLittleOneVisitTapped), symbol: "sparkle")
        let birthdayMenu = NSMenu(title: "Birthday")
        for kind in BirthdayReminder.Kind.allCases {
            let item = NSMenuItem(title: kind.title, action: #selector(testBirthdayTapped(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind.rawValue
            birthdayMenu.addItem(item)
        }
        let birthdayItem = NSMenuItem(title: "Birthday Preview", action: nil, keyEquivalent: "")
        birthdayItem.image = symbolImage("birthday.cake")
        birthdayItem.submenu = birthdayMenu
        testMenu.addItem(birthdayItem)
        addItem(to: testMenu, title: "Update Card Preview", action: #selector(testUpdateCardTapped), symbol: "arrow.down.circle")
        addItem(to: testMenu, title: "Hello After a Long Break Preview", action: #selector(testWelcomeBackTapped), symbol: "sunrise")
        testMenu.addItem(.separator())
        let checkInTestMenu = NSMenu(title: "Interactive Check-In")
        checkInTestMenu.minimumWidth = 240
        addCheckInTestItem(to: checkInTestMenu, title: "Random Choice-Row Variant", style: nil)
        checkInTestMenu.addItem(.separator())
        for style in CheckInStyle.allCases where !style.isBirthday {
            addCheckInTestItem(to: checkInTestMenu, title: style.displayName, style: style)
        }
        checkInTestMenu.addItem(.separator())
        let longSessionItem = NSMenuItem(title: "20-20-20 After 4 Hours On Screen", action: #selector(testLongSessionEyeRestTapped), keyEquivalent: "")
        longSessionItem.target = self
        checkInTestMenu.addItem(longSessionItem)
        let checkInTestItem = NSMenuItem(title: "Interactive Check-In", action: nil, keyEquivalent: "")
        checkInTestItem.image = symbolImage("hand.tap")
        checkInTestItem.submenu = checkInTestMenu
        testMenu.addItem(checkInTestItem)
        let testItem = NSMenuItem(title: "Test", action: nil, keyEquivalent: "")
        testItem.image = symbolImage("wrench.and.screwdriver")
        testItem.submenu = testMenu
        menu.addItem(testItem)

        addItem(
            to: menu,
            title: config.paused ? "Resume Visits" : "Pause Visits",
            action: #selector(togglePauseTapped),
            symbol: config.paused ? "play.circle.fill" : "pause.circle.fill"
        )
        menu.addItem(.separator())

        let frequencyMenu = NSMenu(title: "Visit Timing")
        frequencyMenu.minimumWidth = 270
        addFrequencyItem(to: frequencyMenu, title: "Often · 20–40 min", min: 20, max: 40)
        addFrequencyItem(to: frequencyMenu, title: "Gentle · 45–90 min", min: 45, max: 90)
        addFrequencyItem(to: frequencyMenu, title: "Rare · 2–3 hr", min: 120, max: 180)
        frequencyMenu.addItem(.separator())
        let current = config.customIntervalSeconds ?? Double(config.minMinutes) * 60
        let slider = IntervalSliderView(currentSeconds: current, target: self, action: #selector(intervalSliderMoved(_:)))
        let sliderItem = NSMenuItem()
        sliderItem.view = slider
        frequencyMenu.addItem(sliderItem)
        let frequencyItem = NSMenuItem(title: "Visits · \(frequencySummary)", action: nil, keyEquivalent: "")
        frequencyItem.image = symbolImage("clock")
        frequencyItem.submenu = frequencyMenu
        menu.addItem(frequencyItem)

        let movementMenu = NSMenu(title: "Movement")
        movementMenu.minimumWidth = 230
        addModeItem(to: movementMenu, title: "Roam", mode: "roaming", symbol: "paperplane")
        addModeItem(to: movementMenu, title: "Dock", mode: "docked", symbol: "pin.fill")
        addModeItem(to: movementMenu, title: "Active Window", mode: "window", symbol: "macwindow")
        movementMenu.addItem(.separator())
        let edgeMenu = NSMenu()
        // Docking to the top or bottom edge is what put the parked
        // butterfly and its message right where a MacBook's camera housing
        // (or the menu bar, on non-notched Macs) sits — left/right are the
        // only edges that never compete with either, so those are the only
        // ones offered here now. Roaming visits still use all 4 edges;
        // OverlayWindow avoids the notch itself for those (see
        // ScreenEdge.restPoint's topSafeInset).
        for edge in [ScreenEdge.left, .right] {
            let item = NSMenuItem(title: edge.rawValue.capitalized, action: #selector(dockEdgeTapped(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = edge.rawValue
            item.image = symbolImage(edgeSymbol(for: edge))
            item.state = config.dockEdge == edge.rawValue ? .on : .off
            edgeMenu.addItem(item)
        }
        let edgeItem = NSMenuItem(title: "Dock Edge", action: nil, keyEquivalent: "")
        edgeItem.image = symbolImage("square.dashed")
        edgeItem.submenu = edgeMenu
        // Meaningless in "Active Window" mode — the edge only applies to
        // the fixed screen-edge Dock mode, and the window corner isn't
        // user-chosen there either.
        edgeItem.isEnabled = config.mode == "docked"
        movementMenu.addItem(edgeItem)
        let dragHint = NSMenuItem(
            title: config.mode == "window" ? "Follows Your Active Window" : "Drag Butterfly to Move",
            action: nil,
            keyEquivalent: ""
        )
        dragHint.image = symbolImage(config.mode == "window" ? "macwindow" : "hand.draw")
        dragHint.isEnabled = false
        movementMenu.addItem(dragHint)
        let movementSummary: String
        let movementSymbol: String
        switch config.mode {
        case "docked": movementSummary = "Docked"; movementSymbol = "pin.fill"
        case "window": movementSummary = "Active Window"; movementSymbol = "macwindow"
        default: movementSummary = "Roaming"; movementSymbol = "paperplane"
        }
        let movementItem = NSMenuItem(title: "Movement · \(movementSummary)", action: nil, keyEquivalent: "")
        movementItem.image = symbolImage(movementSymbol)
        movementItem.submenu = movementMenu
        menu.addItem(movementItem)

        let appearanceMenu = NSMenu(title: "Butterfly")
        appearanceMenu.minimumWidth = 280
        addAssetItem(to: appearanceMenu, title: "Surprise Me", index: -1)
        for index in WingAssets.names().indices {
            addAssetItem(to: appearanceMenu, title: "Design \(index + 1)", index: index)
        }
        appearanceMenu.addItem(.separator())
        let sizeSlider = SizeSliderView(currentIndex: config.butterflySizeIndex, target: self, action: #selector(sizeSliderMoved(_:)))
        let sizeSliderItem = NSMenuItem()
        sizeSliderItem.view = sizeSlider
        appearanceMenu.addItem(sizeSliderItem)
        let appearanceItem = NSMenuItem(title: butterflySummary, action: nil, keyEquivalent: "")
        appearanceItem.image = WingAssets.menuImage(at: config.pinnedAssetIndex ?? 0)
        appearanceItem.submenu = appearanceMenu
        menu.addItem(appearanceItem)

        let messageMenu = NSMenu(title: "Message")
        messageMenu.minimumWidth = 270
        let restingSlider = RestingSliderView(currentSeconds: config.restingSeconds, target: self, action: #selector(restingSliderMoved(_:)))
        let restingSliderItem = NSMenuItem()
        restingSliderItem.view = restingSlider
        messageMenu.addItem(restingSliderItem)
        let messageItem = NSMenuItem(title: "Message · \(RestingSliderView.formatted(config.restingSeconds))", action: nil, keyEquivalent: "")
        messageItem.image = symbolImage("text.bubble")
        messageItem.submenu = messageMenu
        menu.addItem(messageItem)
        menu.addItem(.separator())

        addItem(to: menu, title: "Kavii", action: #selector(kaviiTapped), symbol: "wand.and.stars")
        menu.addItem(.separator())

        addToggle(
            to: menu,
            title: "Quiet Hours",
            detail: quietHoursSummary,
            symbol: "moon.stars",
            isOn: config.quietHoursEnabled,
            action: #selector(quietHoursSwitchChanged(_:))
        )
        let hoursMenu = NSMenu(title: "Quiet Hours")
        let hoursItem = NSMenuItem()
        hoursItem.view = QuietHoursView(config: config) { [weak self] edited in
            guard let self else { return }
            self.config.quietHoursEnabled = edited.quietHoursEnabled
            self.config.quietHoursStart = edited.quietHoursStart
            self.config.quietHoursEnd = edited.quietHoursEnd
            self.config.quietOverride = edited.quietOverride
            ConfigStore.save(self.config)
        }
        hoursMenu.addItem(hoursItem)
        let hoursParent = NSMenuItem(title: "Quiet Hours Times", action: nil, keyEquivalent: "")
        hoursParent.image = symbolImage("slider.horizontal.3")
        hoursParent.submenu = hoursMenu
        menu.addItem(hoursParent)
        addToggle(
            to: menu,
            title: "Hide During Meetings",
            detail: "Zoom · Teams · Meet",
            symbol: "video.slash",
            isOn: config.suppressDuringMeetings,
            action: #selector(meetingSuppressionSwitchChanged(_:))
        )
        addToggle(
            to: menu,
            title: "11:11 Wish",
            detail: "Morning and night",
            symbol: "sparkle",
            isOn: config.elevenElevenEnabled,
            action: #selector(elevenElevenSwitchChanged(_:))
        )
        addToggle(
            to: menu,
            title: "Meeting Reminder",
            detail: "\(config.meetingReminderMinutes) min before",
            symbol: "bell",
            isOn: config.meetingReminderEnabled,
            action: #selector(meetingReminderSwitchChanged(_:))
        )
        menu.addItem(.separator())
        addItem(to: menu, title: "Quit Butterfly", action: #selector(quitTapped), keyEquivalent: "q", symbol: "power")
    }

    @discardableResult
    private func addItem(
        to menu: NSMenu,
        title: String,
        action: Selector,
        keyEquivalent: String = "",
        symbol: String? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        if let symbol { item.image = symbolImage(symbol) }
        menu.addItem(item)
        return item
    }

    private func addModeItem(to menu: NSMenu, title: String, mode: String, symbol: String) {
        let item = NSMenuItem(title: title, action: #selector(modeTapped(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = mode
        item.image = symbolImage(symbol)
        item.state = config.mode == mode ? .on : .off
        menu.addItem(item)
    }

    private func addToggle(
        to menu: NSMenu,
        title: String,
        detail: String,
        symbol: String,
        isOn: Bool,
        action: Selector
    ) {
        let item = NSMenuItem()
        item.view = MenuToggleView(
            title: title,
            detail: detail,
            symbol: symbol,
            isOn: isOn,
            target: self,
            action: action
        )
        menu.addItem(item)
    }

    private func addAssetItem(to menu: NSMenu, title: String, index: Int) {
        let item = NSMenuItem(title: title, action: #selector(assetTapped(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = index
        item.image = index == -1 ? symbolImage("sparkles") : WingAssets.menuImage(at: index)
        item.state = index == -1 ? (config.pinnedAssetIndex == nil ? .on : .off) : (config.pinnedAssetIndex == index ? .on : .off)
        menu.addItem(item)
    }

    private func addCheckInTestItem(to menu: NSMenu, title: String, style: CheckInStyle?) {
        let item = NSMenuItem(title: title, action: #selector(testInteractiveCheckInTapped(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = style?.rawValue
        item.image = symbolImage(style == nil ? "shuffle" : "hand.tap")
        menu.addItem(item)
    }

    private func addFrequencyItem(to menu: NSMenu, title: String, min: Int, max: Int) {
        let item = NSMenuItem(title: title, action: #selector(frequencyTapped(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = [min, max]
        item.image = symbolImage(min < 45 ? "hare" : (min >= 120 ? "tortoise" : "clock"))
        item.state = config.customIntervalSeconds == nil && config.minMinutes == min && config.maxMinutes == max ? .on : .off
        menu.addItem(item)
    }

    private var frequencySummary: String {
        if let custom = config.customIntervalSeconds {
            return IntervalSliderView.formatted(custom)
        }
        let minimum = IntervalSliderView.formatted(Double(config.minMinutes) * 60)
        let maximum = IntervalSliderView.formatted(Double(config.maxMinutes) * 60)
        return "\(minimum)–\(maximum)"
    }

    private var quietHoursSummary: String {
        if let today = config.activeQuietOverride() {
            return "Today · \(QuietHoursView.formatted(from: today.start, to: today.end))"
        }
        return QuietHoursView.formatted(from: config.quietHoursStart, to: config.quietHoursEnd)
    }

    private var butterflySummary: String {
        guard let index = config.pinnedAssetIndex else { return "Butterfly · Surprise" }
        return "Butterfly · Design \(index + 1)"
    }

    private func symbolImage(_ name: String) -> NSImage? {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let configured = image.withSymbolConfiguration(configuration) ?? image
        configured.isTemplate = true
        return configured
    }

    private func edgeSymbol(for edge: ScreenEdge) -> String {
        switch edge {
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        case .top: return "arrow.up"
        case .bottom: return "arrow.down"
        }
    }

    @objc private func showNowTapped() { _ = fireVisit(manualOverride: true) }
    @objc private func showLittleOneVisitTapped() { _ = fireVisit(manualOverride: true, forceLittleOne: true) }
    @objc private func showCompanionVisitTapped() { _ = fireVisit(manualOverride: true, forceCompanionVisit: true) }

    /// Opens a check-in on demand so every choice can be exercised without
    /// waiting for the scheduled visit or the occasional-content chance.
    /// Previews the session-aware eye-rest opener ("4 hours of screen —
    /// your eyes filed a complaint") without actually waiting 4 hours.
    @objc private func testLongSessionEyeRestTapped() {
        _ = fireVisit(manualOverride: true, forcedCheckIn: CheckInContent.eyeRestReset(activeSeconds: 4 * 3600))
    }

    @objc private func testInteractiveCheckInTapped(_ sender: NSMenuItem) {
        let style = (sender.representedObject as? String).flatMap(CheckInStyle.init(rawValue:))
        _ = fireVisit(manualOverride: true, forcedCheckIn: style.map(CheckInContent.make) ?? CheckInContent.random())
    }
    @objc private func testBirthdayTapped(_ sender: NSMenuItem) {
        let kind = (sender.representedObject as? String).flatMap(BirthdayReminder.Kind.init(rawValue:))
        _ = showBirthday(kind: kind ?? .countdown, scheduled: false)
    }
    @objc private func testWelcomeBackTapped() { showHello(away: 3 * 3600) }
    @objc private func checkForUpdatesTapped() { checkForUpdates(showResult: true) }
    @objc private func updateTapped() {
        guard let latestRelease else { return }
        startSelfUpdate(release: latestRelease, fromCard: false)
    }

    /// Downloads, installs, and relaunches in place — a single click
    /// instead of sending the user to the GitHub release page to copy and
    /// run a terminal command themselves. Falls back to that page only if
    /// the release has no matching download asset to fetch.
    /// `fromCard`: started from an Update Now button on a butterfly card,
    /// which is now showing its own "Updating…" progress (UpdatingVisit)
    /// and needs to hear about any outcome that isn't a relaunch so it
    /// doesn't sit there spinning. The menu's Update item has no card,
    /// so it keeps the separate notice instead.
    private func startSelfUpdate(release: GitHubRelease, fromCard: Bool = true) {
        func didNotRelaunch(cardLine: String, notice: String) {
            if fromCard {
                NotificationCenter.default.post(name: .butterflyUpdateDidNotRelaunch, object: cardLine)
            } else {
                showUpdateMessage(notice)
            }
        }
        guard !isUpdating else {
            if fromCard { NotificationCenter.default.post(name: .butterflyUpdateDidNotRelaunch, object: "Already updating — hang tight.") }
            return
        }
        // A `swift run` dev build has no bundle version, so it always
        // looks outdated and always offers Update — and a real self-update
        // from it overwrites the *installed* /Applications app and quits
        // the dev build (caught in a debugger: one menu Update click did
        // exactly that). Dev builds act out the progress card instead,
        // without touching the real install.
        if isDevBuild {
            if fromCard {
                // Plays the whole real sequence (updating -> done -> exit)
                // so the motion can be checked, just without installing.
                previewUpdateCompletion(line: "Dev build — nothing installed.")
            } else {
                showUpdateMessage("Dev build — self-update is off here.")
            }
            return
        }
        isUpdating = true
        if !fromCard { Haptics.tap() } // a card's button already taps on click
        if let menu = statusItem?.menu { rebuildMenu(menu) }
        // `release` is whatever the last check found — up to 6 hours old
        // by the time someone clicks. Several releases can land in that
        // window, so ask again right now and install the newest one; one
        // click should always jump straight to latest, never to an
        // in-between version that's about to be superseded. If the
        // re-check fails (offline, rate-limited), the known release is
        // still newer than what's installed, so use that.
        updateChecker.check { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                var target = release
                switch result {
                case .success(let fresh?):
                    target = fresh
                    self.latestRelease = fresh
                case .success(nil):
                    // Nothing newer any more (the release was withdrawn):
                    // drop the dot instead of installing the stale one.
                    self.isUpdating = false
                    self.latestRelease = nil
                    self.configureStatusIcon(updateAvailable: false)
                    if let menu = self.statusItem?.menu { self.rebuildMenu(menu) }
                    didNotRelaunch(cardLine: "You're already up to date.", notice: "Butterfly is up to date.")
                    return
                case .failure:
                    break
                }
                self.install(target, fromCard: fromCard, didNotRelaunch: didNotRelaunch)
            }
        }
    }

    private func install(_ release: GitHubRelease, fromCard: Bool, didNotRelaunch: @escaping (_ cardLine: String, _ notice: String) -> Void) {
        guard let downloadURL = release.appDownloadURL else {
            isUpdating = false
            if let menu = statusItem?.menu { rebuildMenu(menu) }
            NSWorkspace.shared.open(release.htmlURL)
            if fromCard { NotificationCenter.default.post(name: .butterflyUpdateDidNotRelaunch, object: "Opened the download page instead.") }
            return
        }
        selfUpdater.update(downloadURL: downloadURL, version: release.version, beforeRelaunch: { relaunch in
            guard fromCard else { relaunch(); return }
            // The card plays its completion + exit, then relaunches. If no
            // card is listening (the user closed it with the x while it
            // was installing), this fallback still relaunches — the
            // handle makes a second call a no-op.
            let handle = RelaunchHandle(completionLine: "Restarting Butterfly…", relaunch: relaunch)
            NotificationCenter.default.post(name: .butterflyUpdateWillRelaunch, object: handle)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { relaunch() }
        }) { [weak self] error in
            guard let self, let error else { return }
            // Only reached on failure — success replaces this process
            // entirely (SelfUpdater terminates the app once the new one is
            // already launched).
            self.isUpdating = false
            if let menu = self.statusItem?.menu { self.rebuildMenu(menu) }
            didNotRelaunch(
                "Update failed — try the menu.",
                "Could not install the update automatically.\n\(error.localizedDescription)\n\nYou can also open the download page instead."
            )
        }
    }

    /// Acts out a successful install on whatever update card is showing,
    /// without installing anything — for dev builds and the Test menu.
    private func previewUpdateCompletion(line: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            NotificationCenter.default.post(name: .butterflyUpdateWillRelaunch, object: RelaunchHandle(completionLine: line, relaunch: {}))
        }
    }

    /// Test menu: the full Update Now flow — card, press, "Updating…",
    /// bar fills, "Done", exit — with nothing downloaded or installed,
    /// so the motion can be seen without waiting for a real release.
    @objc private func testUpdateCardTapped() {
        presentBubbleNotice(message: "A new Butterfly (v9.9.9) is ready.", actionTitle: "Update Now") { [weak self] in
            self?.previewUpdateCompletion(line: "Preview done — nothing installed.")
        }
    }

    private static let lastLaunchedVersionKey = "lastLaunchedVersion"

    /// The other half of the updating animation: a successful self-update
    /// terminates this process mid-"Updating…", so the only place to say
    /// "it worked" is the new version's first launch.
    private func announceUpdateIfJustInstalled() {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: Self.lastLaunchedVersionKey)
        defaults.set(installedVersion, forKey: Self.lastLaunchedVersionKey)
        guard let previous, previous != installedVersion else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.presentBubbleNotice(message: "Updated to v\(self.installedVersion) 🦋")
        }
    }

    private var installedVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    private func configureStatusIcon(updateAvailable: Bool) {
        guard let button = statusItem.button else { return }
        button.title = ""
        button.image = updateAvailable ? updateStatusIcon : regularStatusIcon
        button.imagePosition = .imageOnly
        button.toolTip = updateAvailable ? "Butterfly — update available" : "Butterfly"
        button.setAccessibilityLabel(updateAvailable ? "Butterfly, update available" : "Butterfly")
    }

    private func makeStatusIcon(updateAvailable: Bool) -> NSImage {
        let canvasSize = NSSize(width: 20, height: 18)
        guard let url = Bundle.module.url(forResource: "ICON", withExtension: "svg"),
              let source = NSImage(contentsOf: url) else {
            let fallback = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Butterfly") ?? NSImage(size: canvasSize)
            fallback.size = canvasSize
            fallback.isTemplate = true
            return fallback
        }

        let sourceAspect = source.size.width / max(source.size.height, 1)
        let artworkHeight: CGFloat = 14
        let artworkWidth = min(18, artworkHeight * sourceAspect)
        let artworkRect = NSRect(
            x: (canvasSize.width - artworkWidth) / 2,
            y: (canvasSize.height - artworkHeight) / 2,
            width: artworkWidth,
            height: artworkHeight
        )

        let icon = NSImage(size: canvasSize, flipped: false) { _ in
            source.draw(in: artworkRect, from: .zero, operation: .sourceOver, fraction: 1)
            if updateAvailable {
                // A blue dot means the image can't be a template, so the
                // butterfly takes the menu bar's text colour by hand.
                NSColor.labelColor.set()
                artworkRect.fill(using: .sourceAtop)
                NSColor.systemBlue.setFill()
                NSBezierPath(ovalIn: NSRect(x: 14, y: 12, width: 5.5, height: 5.5)).fill()
            }
            return true
        }
        icon.isTemplate = !updateAvailable
        icon.cacheMode = .never   // redrawn when light/dark changes
        icon.accessibilityDescription = updateAvailable ? "Butterfly, update available" : "Butterfly"
        return icon
    }

    /// A copy left running after a newer one was installed keeps showing the
    /// update dot, next to the new one. The newest launch wins.
    private func quitOlderCopies() {
        guard let identifier = Bundle.main.bundleIdentifier else { return }
        let me = NSRunningApplication.current
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        where other != me && (other.launchDate ?? .distantPast) < (me.launchDate ?? Date()) {
            other.terminate()
        }
    }

    /// `swift run` builds have no bundle version, so there is nothing to
    /// compare a release against.
    private var isDevBuild: Bool {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") == nil
    }

    /// `then` reports whether an update card went up.
    private func checkForUpdates(showResult: Bool, then: ((Bool) -> Void)? = nil) {
        guard !isDevBuild else {
            if showResult { showUpdateMessage("Dev build — updates are off here.") }
            then?(false)
            return
        }
        updateChecker.check { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let release):
                    self.latestRelease = release
                    self.configureStatusIcon(updateAvailable: release != nil)
                    if let menu = self.statusItem?.menu { self.rebuildMenu(menu) }
                    let nudged = !showResult && self.nudgeAboutUpdateIfNeeded()
                    defer { then?(nudged) }
                    if showResult {
                        if let release {
                            let shown = self.presentBubbleNotice(
                                message: "A new Butterfly (v\(release.version)) is ready.",
                                actionTitle: "Update Now"
                            ) { [weak self] in self?.startSelfUpdate(release: release) }
                            if shown { self.markUpdateShown(release) }
                        } else {
                            self.showUpdateMessage("Butterfly is up to date.")
                        }
                    }
                case .failure(let error) where showResult:
                    self.showUpdateMessage("Could not check for updates.\n\(error.localizedDescription)")
                    then?(false)
                case .failure:
                    then?(false)
                }
            }
        }
    }

    private func showUpdateMessage(_ message: String) {
        presentBubbleNotice(message: message)
    }

    /// The one place any of this app's own status notices (update
    /// available, up to date, update failed) actually reach the screen —
    /// via the same click-through-safe bubble every ordinary visit uses,
    /// never NSAlert. An accessory (LSUIElement) app like this one has no
    /// reliable way to bring a real NSAlert's window to the front:
    /// NSApp.activate is refused unless the current frontmost app yields,
    /// which nothing does for an accessory app, so the alert could show up
    /// not-key/not-frontmost — a click meant to dismiss it then lands on
    /// whatever app actually was frontmost instead, which is exactly the
    /// "click outside the message does something wrong" bug this removes.
    @discardableResult
    private func presentBubbleNotice(message: String, actionTitle: String? = nil, onTapped: (() -> Void)? = nil) -> Bool {
        let displayWidth = ButterflySize.width(forIndex: config.butterflySizeIndex)
        // The long hold is only for notices with a button to aim at; a
        // plain status line ("up to date") should just be read and go.
        let restingSeconds = actionTitle == nil ? 4 : max(config.restingSeconds, 14)
        if config.mode == "docked" || config.mode == "window" {
            guard let dockedOverlay, dockedOverlay.isAvailable else { return false }
            dockedOverlay.visit(message: message, pinnedAssetIndex: config.pinnedAssetIndex, displayWidth: displayWidth, restingSeconds: restingSeconds, actionTitle: actionTitle, onTapped: onTapped)
            return true
        } else if let overlay = overlays.filter({ $0.isAvailable }).randomElement() {
            overlay.visit(message: message, pinnedAssetIndex: config.pinnedAssetIndex, displayWidth: displayWidth, restingSeconds: restingSeconds, actionTitle: actionTitle, onTapped: onTapped)
            return true
        }
        return false
    }

    /// The update reminder used to ride only on scheduled visits — so when
    /// visits themselves were broken (v1.0.19-1.0.31 never fired any, from
    /// a wrong idle-time API argument), the one channel that would have
    /// told people to update was dead too, and they had no way to learn
    /// the fix existed. This delivers it independently of the visit
    /// scheduler, right when a check finds a newer version: for main
    /// updates (repeating as UpdateReminder allows), and only when a gentle moment (not paused, not
    /// quiet hours, not in a meeting, someone actually at the keyboard).
    /// If it can't show now, the next periodic re-check simply tries again.
    @discardableResult
    private func nudgeAboutUpdateIfNeeded() -> Bool {
        guard let release = unannouncedMainUpdate,
              !isUpdating, Date() >= settlingUntil, isGoodMomentToInterrupt
        else { return false }
        let shown = presentBubbleNotice(
            message: "A new Butterfly (v\(release.version)) is ready.",
            actionTitle: "Update Now"
        ) { [weak self] in self?.startSelfUpdate(release: release) }
        if shown { markUpdateShown(release) }
        return shown
    }

    /// For cards the user didn't ask for: not paused, not in quiet hours,
    /// someone at the keyboard, and not in a meeting.
    private var isGoodMomentToInterrupt: Bool {
        isReadyToBeSeen && !config.paused && !config.isQuietHour() && !activityTracker.isIdle
            && (!config.suppressDuringMeetings || (!MeetingDetector.isMeetingAppActive && !meetingCalendar.isVideoMeetingActive()))
    }

    /// Re-checks while running — the launch-only check meant a Mac left on
    /// for weeks never learned a new version existed.
    private func startPeriodicUpdateChecks() {
        updateCheckTimer?.invalidate()
        // Hourly stays well inside GitHub's limit for anonymous requests.
        let timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            self?.checkForUpdates(showResult: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        updateCheckTimer = timer
    }

    @objc private func macWentToSleep() {
        wakeGreeting.sleep()
        settlingUntil = .distantPast
    }

    /// Asked of the system each time, not remembered from notifications,
    /// whose order around sleep and wake is not dependable (a late "locked"
    /// notice once cancelled the smile).
    private var isReadyToBeSeen: Bool {
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return false }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["CGSSessionScreenIsLocked"] as? Bool) != true
    }

    private func whenReadyToBeSeen(wake id: Int, then action: @escaping () -> Void) {
        ReadinessWait.run(
            isReady: { [weak self] in self?.isReadyToBeSeen ?? false },
            isStillWanted: { [weak self] in self.map { $0.wakeID == id && $0.wakeGreeting.asleepSince == nil } ?? false },
            then: action
        )
    }

    /// Opening the lid: first a quick smile once the desktop is showing, then,
    /// after the user has been back for a while, an update check and maybe a
    /// welcome card (an update card takes its place, never both).
    @objc private func macWokeUp() {
        guard let away = wakeGreeting.wake() else { return }
        wakeID += 1
        let id = wakeID
        settlingUntil = .distantFuture
        lastWakeAt = Date()
        scheduleNext()   // a fresh interval: the hello comes first, never a reminder
        func current(_ self: AppDelegate) -> Bool { id == self.wakeID && self.wakeGreeting.asleepSince == nil }

        if wakeGreeting.shouldSmile(after: away) {
            whenReadyToBeSeen(wake: id) { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard let self, current(self), self.canSmile else { return }
                    if self.showHello(away: away) { self.wakeGreeting.markSmiled(); return }
                    // Something was still on screen: try once more shortly.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                        guard current(self), self.canSmile else { return }
                        if self.showHello(away: away) { self.wakeGreeting.markSmiled() }
                    }
                }
            }
        }
        whenReadyToBeSeen(wake: id) { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + WakeGreeting.settleDelay) {
                guard let self, current(self) else { return }
                self.settlingUntil = .distantPast
                // Only the quiet background update check now: the hello
                // above is the one and only greeting for this wake.
                self.checkForUpdates(showResult: false)
            }
        }
    }

    /// The smile is too small to need the keyboard to be busy (unlocking may
    /// not even count as activity), but it still respects pause, quiet hours
    /// and meetings.
    private var canSmile: Bool {
        isReadyToBeSeen && !config.paused && !config.isQuietHour()
            && (!config.suppressDuringMeetings || (!MeetingDetector.isMeetingAppActive && !meetingCalendar.isVideoMeetingActive()))
    }

    /// The one hello for a wake, gone in a few seconds. Not kept for Show
    /// Last Again, so it never replaces a real message there.
    @discardableResult
    private func showHello(away: TimeInterval) -> Bool {
        let hour = Calendar.current.component(.hour, from: Date())
        var visit = LastVisit(
            message: WakeGreeting.hello(away: away, hour: hour, last: lastSmileText),
            restingSeconds: away >= WakeGreeting.longBreak ? 4 : 3,
            displayWidth: ButterflySize.width(forIndex: config.butterflySizeIndex)
        )
        lastSmileText = visit.message
        return dispatch(&visit)
    }

    private var lastSmileText: String?

    @objc private func togglePauseTapped() {
        let wasPaused = config.paused
        config.paused.toggle()
        ConfigStore.save(config)
        if wasPaused && !config.paused {
            fireVisit()
            scheduleNext()
        }
    }
    @objc private func frequencyTapped(_ sender: NSMenuItem) { guard let pair = sender.representedObject as? [Int], pair.count == 2 else { return }; config.minMinutes = pair[0]; config.maxMinutes = pair[1]; config.customIntervalSeconds = nil; ConfigStore.save(config); scheduleNext() }
    @objc private func intervalSliderMoved(_ sender: NSSlider) { guard let view = sender.superview as? IntervalSliderView else { return }; config.customIntervalSeconds = view.sliderMoved(); ConfigStore.save(config); scheduleNext() }
    @objc private func sizeSliderMoved(_ sender: NSSlider) { guard let view = sender.superview as? SizeSliderView else { return }; config.butterflySizeIndex = view.sliderMoved(); ConfigStore.save(config); applyDockedAppearance() }
    @objc private func restingSliderMoved(_ sender: NSSlider) { guard let view = sender.superview as? RestingSliderView else { return }; config.restingSeconds = view.sliderMoved(); ConfigStore.save(config) }
    @objc private func modeTapped(_ sender: NSMenuItem) { guard let mode = sender.representedObject as? String, mode != config.mode else { return }; config.mode = mode; ConfigStore.save(config); rebuildOverlays() }
    @objc private func dockEdgeTapped(_ sender: NSMenuItem) { guard let raw = sender.representedObject as? String, let edge = ScreenEdge(rawValue: raw) else { return }; config.dockEdge = raw; config.dockPositionFraction = nil; ConfigStore.save(config); dockedOverlay?.updateEdge(edge, positionFraction: nil) }
    @objc private func assetTapped(_ sender: NSMenuItem) { guard let index = sender.representedObject as? Int else { return }; config.pinnedAssetIndex = index == -1 ? nil : index; ConfigStore.save(config); applyDockedAppearance() }

    private func applyDockedAppearance() {
        dockedOverlay?.applyAppearance(pinnedAssetIndex: config.pinnedAssetIndex, displayWidth: ButterflySize.width(forIndex: config.butterflySizeIndex))
    }

    @objc private func quietHoursSwitchChanged(_ sender: NSSwitch) {
        config.quietHoursEnabled = sender.state == .on
        ConfigStore.save(config)
    }

    @objc private func meetingSuppressionSwitchChanged(_ sender: NSSwitch) {
        config.suppressDuringMeetings = sender.state == .on
        ConfigStore.save(config)
    }

    @objc private func elevenElevenSwitchChanged(_ sender: NSSwitch) {
        config.elevenElevenEnabled = sender.state == .on
        ConfigStore.save(config)
    }

    @objc private func meetingReminderSwitchChanged(_ sender: NSSwitch) {
        config.meetingReminderEnabled = sender.state == .on
        ConfigStore.save(config)
        updateMeetingReminderTimer()
    }

    @objc private func kaviiTapped() {
        guard let screen = preferredScreen else { return }
        // Rebuilt for each show so it matches the current displays.
        if kaviiRevealOverlay?.isAvailable ?? true { kaviiRevealOverlay = KaviiRevealOverlay(screen: screen) }
        kaviiRevealOverlay?.show()
    }

    /// Menu-bar apps do not always have a key window, so NSScreen.main can be
    /// nil. The first screen is the reliable fallback for docked/reveal UI.
    private var preferredScreen: NSScreen? {
        NSScreen.main ?? NSScreen.screens.first
    }

    private func updateMeetingReminderTimer() {
        meetingReminderTimer?.invalidate()
        meetingReminderTimer = nil
        remindedMeetingID = nil
        guard config.meetingReminderEnabled else { return }
        meetingCalendar.requestAccess { [weak self] granted in
            // The permission prompt can be answered after the toggle changed.
            guard let self, granted, self.config.meetingReminderEnabled else { return }
            self.meetingReminderTimer?.invalidate()
            self.meetingReminderTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                self?.checkMeetingReminder()
            }
            self.checkMeetingReminder()
        }
    }

    private func checkMeetingReminder() {
        guard config.meetingReminderEnabled,
              let meeting = meetingCalendar.nextVideoMeeting() else { return }
        let secondsUntilMeeting = meeting.startDate.timeIntervalSinceNow
        let reminderWindow = Double(config.meetingReminderMinutes * 60)
        // Recurring events share one identifier, so include the start time.
        let reminderID = "\(meeting.identifier)@\(meeting.startDate.timeIntervalSince1970)"
        guard secondsUntilMeeting > 0, secondsUntilMeeting <= reminderWindow,
              remindedMeetingID != reminderID else { return }
        let minutes = max(1, Int((secondsUntilMeeting / 60).rounded()))
        // Left unmarked if it couldn't be shown, so the next tick retries.
        if fireVisit(announcement: "Your call starts in \(minutes) min — a sip of water first? 🦋") {
            remindedMeetingID = reminderID
        }
    }
    @objc private func quitTapped() { NSApplication.shared.terminate(nil) }
}
