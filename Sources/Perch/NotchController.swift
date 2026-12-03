import AppKit
import Carbon
import WebKit
import ServiceManagement
import PerchCore

/// Owns the state machine, the transparent panel, and the web view that draws the card.
@MainActor
final class NotchController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private let panel = NotchPanel()
    private let web: CardWebView
    private var machine: NotchMachine
    private var projects: [Project]
    private let provider: SessionProviding
    private var screen: NSScreen
    private var info: ScreenInfo
    private var contentSize = CGSize(width: NotchGeometry.cardWidth, height: 160)
    /// An open Settings menu that hangs past the card's foot: its box from the card's top centre, as the page measured it.
    private var menuBox: CGRect?
    private var timerToken = 0
    private var timer: Task<Void, Never>?
    private var keyMonitor: Any?
    private var mouseMonitors: [Any] = []
    private var ready = false
    /// What you typed in the list to narrow it. Cleared when the card closes.
    private var listField = FilterField()
    private var listQuery: String { get { listField.text } set { listField.text = newValue } }
    /// The app icons this page has. Nil until sent, and again after the page reloads.
    private var iconKeys: Set<String>?
    private var iconsCheckedAt = Date.distantPast
    private var activity: NSObjectProtocol?
    private var snoozeTask: Task<Void, Never>?
    private var hoverTask: Task<Void, Never>?
    /// The cursor is on the tab or notch, so it leans toward you.
    private var tabHot = false
    /// The pointer is on something to click, the page says (from what it marks under the pointer). WebKit shows the hand
    /// itself only on a card with the keyboard; a card without it hears no pointer moves, so Perch shows it.
    private var handCursor = false
    /// The pointer is on words that can be selected (the page says), so Perch shows the I-beam on a card without the keyboard.
    private var textCursor = false
    /// Words are selected on the card. It stays open while they are: no countdown, and the pointer can leave it.
    private var textSelected = false
    /// When the cursor left a hover-opened card. It closes only if it stays away for a moment.
    private var leftCardAt: Date?
    /// Opened by resting on the notch: no countdown, and it closes the moment the cursor leaves the card.
    private var openedByHover = false
    /// The list has a row lit (the page says: the pointer is on one, or the keys chose it). With none, Return, Right and Tab open nothing.
    private var listMarked = true
    private var openedAt = Date.distantPast
    /// Perch spoke up on its own: it must not take the keyboard from whatever you are typing in. A click gives it focus.
    private var proactiveOpen = false
    /// The "Remind me in" choices are showing in place of the buttons.
    private var snoozeMenuOpen = false
    /// The reply field is showing; keys go to it.
    private var replyOpen = false
    /// The More popup is showing ("menu", "rename", "archive" or "delete", else empty): it holds the card open and takes the keys.
    private var manageMode = ""
    /// Rename, archive or delete is under way: the card stays, even while the Claude app comes forward for it.
    private var manageBusy = false
    /// Whether the list or card had the keyboard when a rename, archive or delete began: it takes it back after.
    private var manageHadKeys = false
    /// A name you just gave a session, shown until a scan reads it from the agent (or 40 s pass), by project id.
    private var renamed: [String: (name: String, until: Date)] = [:]
    /// Preview: the agent's whole last message on the card, with no reply field.
    private var previewOpen = false
    /// What you have typed in each session's reply and not sent, by project id. Kept while Perch runs, not on disk: closing
    /// the card (a click in Finder to copy a path) keeps it, and the reply field opens with it again.
    private var drafts: [String: String] = [:]
    /// An update of Perch itself, as the page draws it (Updater).
    var updateInfo: UpdateInfo? { didSet { if updateInfo != oldValue { push() } } }
    var onUpdateAction: ((String) -> Void)?
    /// The first start after an update has something to say: what is new, held until Perch can show it (nothing else on the
    /// notch, no call). It takes no keyboard; Command+Option+Return is Got it, registered only while it shows.
    private var whatsNew: (version: String, notes: UpdateNotes)?
    var onWhatsNewKey: ((Bool) -> Void)?
    func showWhatsNew(version: String, notes: UpdateNotes) { whatsNew = (version, notes); tryWhatsNew(0) }
    private func tryWhatsNew(_ tries: Int) {
        guard whatsNew != nil, tries < 40 else { if tries >= 40 { whatsNew = nil }; return }
        guard ready, machine.phase == .idle, activityMode == "", !quietNow() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.tryWhatsNew(tries + 1) }
            return
        }
        openedByHover = false; proactiveOpen = false; openedAt = Date(); leftCardAt = nil; prepareToShow(); send(.openWhatsNew)
    }
    /// Got it goes on to the list, lit on its top row as when the list is opened.
    func whatsNewDone() { if machine.phase == .whatsNew { send(.confirm); selectTopRow() } }
    var canUpdate = false
    /// Nothing on screen and nothing half written: a safe moment for an update to restart Perch.
    var isQuiet: Bool { machine.phase == .idle && drafts.values.allSatisfy { $0.isEmpty } }
    /// What showed when the card or list was put away, for Command+Option to bring back (PutAway).
    private var putAway: PutAway?
    /// The card takes the keyboard when the pointer comes onto it, or when a hovered card gets something to answer:
    /// once, never again while things stay that way. An app that takes the keyboard after that (Raycast, Spotlight)
    /// keeps it, or Perch would snatch it back within a frame and close it.
    private var pointerOnCard = false
    private var tookKeysForAsk = false
    private var askedForAccessibility = false
    /// A reply typed before Perch had Accessibility, held until it is on (Allow and send).
    private var waitingReply: (id: String, text: String)?
    private var waitingTask: Task<Void, Never>?
    /// After a card closes, hovering won't reopen it until the cursor has left the notch once.
    private var hoverLatched = false
    /// Simulation mode: the welcome card stays until you act on it.
    var holdOpen = false
    /// How long "Not now" hides the card before it comes back.
    var snoozeSeconds: Double = 30 * 60
    /// "Not now" holds until then: coming back from a break does not override it.
    private var snoozedUntil = Date.distantPast
    /// When you last saw each session's latest activity, by session id.
    private var seen = Prefs.seen
    /// When Perch last switched Claude's window to a session behind your back to send a reply, by the app's session id.
    private var shownQuietly: [String: Date] = [:]
    /// The project on the welcome card right now, and since when. A second on screen counts as seen.
    private var viewing: (id: String, since: Date)?
    /// Your last break: when you left and when you came back.
    private var lastAway: (since: Date, back: Date)?
    /// A proactive card held back by a call; it shows when the call is over.
    private var held: (reminder: Bool, until: Date)?
    private var heldTask: Task<Void, Never>?
    /// The first scan has finished, so an empty list really is empty.
    private var scannedOnce = false
    /// You asked for the card before the first scan finished: the list shows "Looking" and turns into the card when it can.
    private var openWhenScanned = false
    /// What the hooks said about each session, by session id. It beats the transcript's guess.
    private let hookServer = HookServer()
    private var live: [String: LiveStatus] = [:]
    /// The scan as it came, before live status, model words and ordering.
    private var base: [Project] = []

    init(provider: SessionProviding) {
        self.provider = provider
        projects = []
        machine = NotchMachine(projectCount: 0)
        // With Show Perch on set to a screen, the resting notch starts there, so the first activity grows where it should.
        screen = Prefs.showOn == .mouse ? ScreenChooser.home() : ScreenChooser.rest()
        info = screen.screenInfo
        // Without this macOS naps an app with no visible window, which makes cursor polling erratic.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Watching the cursor for the notch")

        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()
        config.userContentController = controller
        web = CardWebView(frame: .zero, configuration: config)
        super.init()
        // Pull requests: whether the GitHub CLI works is asked now and again; an answer from GitHub changes what the list shows.
        let pulls = PullRequestState.shared
        pulls.checker.onUpdate = { [weak self] in Task { @MainActor in self?.refreshProjects() } }
        pulls.refreshAvailability(force: true) { [weak self] in Task { @MainActor in self?.refreshProjects(); self?.push() } }
        // A card that offers Reply (one asking you something has no field to drop into), or a new session's prompt.
        web.takesFiles = { [weak self] in
            if self?.machine.phase == .newSession { return true }
            if self?.machine.phase == .settings { return self?.feedbackOpen == true }   // Send feedback's field
            guard let self, self.machine.phase == .open, self.projects.indices.contains(self.machine.selected) else { return false }
            return self.projects[self.machine.selected].ask == nil
        }
        web.onDrag = { [weak self] n, at in
            self?.web.evaluateJavaScript("window.perch && window.perch.dragOver(\(n), \(at.x), \(at.y))", completionHandler: nil)
        }
        web.onFiles = { [weak self] paths in
            guard let self, self.machine.phase == .open || self.machine.phase == .newSession || (self.machine.phase == .settings && self.feedbackOpen) else { return false }
            // Dropped on the card: it takes the keyboard, as a click on it would, so you can type around the path.
            self.addPaths(paths); self.panel.makeKey(); return true
        }
        controller.add(WeakHandler(self), name: "perch")
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        web.navigationDelegate = self
        panel.contentView = web
        place(on: screen)
        panel.orderFrontRegardless()

        if let index = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "ui") {
            web.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
        } else {
            NSLog("Perch: ui/index.html is missing from the app bundle")
        }
        installMouseMonitors()
        Self.setsCursorInBackground()
        hookServer.onEvent = { [weak self] e in self?.hookEvent(e) }
        hookServer.onAbandoned = { [weak self] id in self?.askWentAway(id) }
        hookServer.keepHolding = { [weak self] sid in
            guard let self else { return true }
            let here = self.youAreIn().maybe
            return !self.projects.contains { ($0.sessionId ?? $0.id) == sid && here.contains($0.id) }
        }
        hookServer.start()
        startRefreshing()
        startWatchingFocus()
        startWatchingAccess()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.machine.phase == .settings { self.push(); return }   // Show Perch on lists the displays now connected
                guard self.machine.phase == .idle else { return }
                self.place(on: ScreenChooser.rest()); self.push()
            }
        }
    }

    // MARK: public actions
    /// `proactive` is Perch speaking up on its own (you came back from being away, a snooze ended). Then it never
    /// talks about the session you are already in: that one goes to the back, and if it is the only one, nothing shows.
    /// `reminder` is a "Not now" coming due; it is the one proactive open a snooze allows.
    /// `awaySince` is when you left, for "Finished 12m after you left".
    func comeBack(byHover: Bool = false, proactive: Bool = false, reminder: Bool = false, awaySince: Date? = nil) {
        guard machine.phase == .idle else { return }
        // Resting on the notch soon after you put away a reply you were writing brings that back, words and all.
        if byHover, putAway?.replying == true, reopen(byHover: true) { return }
        if let since = awaySince { lastAway = (since, Date()) }
        if proactive && !reminder && Date() < snoozedUntil { return }
        // On a call, on camera or presenting: hold the card until that is over.
        if proactive, let why = Quiet.reason() { holdUntilQuiet(reminder: reminder, why: why); return }
        if !proactive && !byHover {
            // You asked for it yourself, so the snooze is over. With nothing to show yet, the list says so instead of doing nothing.
            snoozeTask?.cancel(); snoozedUntil = .distantPast; held = nil
            if projects.isEmpty { openWhenScanned = !scannedOnce; toggleSwitcher(); return }
        }
        if proactive {
            let active = youAreIn().maybe
            if reminder {
                guard projects.contains(where: { !active.contains($0.id) }) else { return }
            } else {
                // Speak up only when something happened since you last looked: a session finished, asked you something or stopped.
                let news = projects.filter { !active.contains($0.id) && isNews($0) }.sorted { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
                guard !news.isEmpty else { return }
                let first = Set(news.map(\.id))
                projects = news + projects.filter { !first.contains($0.id) }
            }
            projects = projects.filter { !active.contains($0.id) } + projects.filter { active.contains($0.id) }
        }
        openedByHover = byHover; proactiveOpen = proactive; openedAt = Date(); leftCardAt = nil; prepareToShow(); send(.comeBack)
        refreshProjects()   // the card shows what we have now and updates itself a moment later
    }

    // MARK: the live activity
    /// What the notch shows beside the camera when an answer or a request arrives (app.js activity): "", "wings" or "full".
    private var activityMode = ""
    /// The activity shows a question (its row, or the wings): the shortcut that opens Perch opens it on the card.
    private var activityCard = false
    private var activitySize = CGSize.zero
    /// Registers the Command+Option keys its buttons answer to, and drops them when it goes.
    var onActivityKeys: (([String]) -> Void)?
    /// R on a card that has the keyboard is a Perch shortcut while it shows (`replyKeyOn`), not only a key in the panel:
    /// macOS lets an app come to the front right after its own shortcut, and the reply needs Perch in front so a
    /// launcher's paste (Raycast's clipboard) lands in it.
    var onReplyKey: ((Bool) -> Void)?
    private var replyKeyOn = false
    private func updateReplyKey() {
        let asking = projects.indices.contains(machine.selected) && projects[machine.selected].ask != nil
        let want = machine.phase == .open && panel.isKeyWindow && !replyOpen && manageMode.isEmpty && !asking && recorder == nil
        guard want != replyKeyOn else { return }
        replyKeyOn = want; onReplyKey?(want)
        if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil { NSLog("Perch reply key: \(want)") }
    }
    /// A reply brought back (Command+Option on a card put away mid-reply): opened through Perch's own R shortcut, pressed
    /// for you, as only that lets Perch come to the front. Without the shortcut (a card without the keyboard), just opened.
    private func openReplyInFront() {
        updateReplyKey()
        guard replyKeyOn, let src = CGEventSource(stateID: .hidSystemState) else {
            web.evaluateJavaScript("window.perch && window.perch.replyMenu(true)", completionHandler: nil); return
        }
        for down in [true, false] { CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_R), keyDown: down)?.post(tap: .cghidEventTap) }
    }
    func replyKey() {
        if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil { NSLog("Perch reply key pressed, active \(NSApp.isActive)") }
        guard machine.phase == .open, !replyOpen else { return }
        // No activation here: the reply opens in the key panel and the app you are in stays in front (frontForReply).
        web.evaluateJavaScript("window.perch && window.perch.replyMenu(true)", completionHandler: nil)
    }
    func playActivityDemo() { web.evaluateJavaScript("window.perch && window.perch.actDemo()", completionHandler: nil) }
    func activityKey(_ name: String) { web.evaluateJavaScript("window.perch && window.perch.actKey('\(name)')", completionHandler: nil) }
    func activityKeysMissed(_ names: [String]) {
        let list = names.map { "'\($0)'" }.joined(separator: ",")
        web.evaluateJavaScript("window.perch && window.perch.actNoKeys && window.perch.actNoKeys([\(list)])", completionHandler: nil)
    }

    /// The notch grown for the activity, in screen coordinates.
    /// The live activity takes the pointer (clicks, resting holds it) when it shows its row, or an update's peek, which a click opens.
    private var activityTakesPointer: Bool { activityMode == "full" || activityMode == "peek" }
    private var activityRect: CGRect {
        CGRect(x: info.frame.midX - activitySize.width / 2, y: info.frame.maxY - activitySize.height, width: activitySize.width, height: activitySize.height)
    }

    /// Opens that session's card as if you asked for it, with the keyboard, so A, D and Esc answer it; Reply opens its field, Preview the whole message.
    private func openCard(for id: String, reply: Bool, preview: Bool = false) {
        guard machine.phase == .idle, let i = projects.firstIndex(where: { $0.id == id }) else { return }
        projects.insert(projects.remove(at: i), at: 0)
        comeBack()
        if reply { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.web.evaluateJavaScript("window.perch && window.perch.replyMenu(true)", completionHandler: nil) } }
        else if preview { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.web.evaluateJavaScript("window.perch && window.perch.previewMenu(true)", completionHandler: nil) } }
    }

    /// Calls and presentations, checked at most every few seconds: push() runs often.
    private var quietChecked: (at: Date, on: Bool) = (.distantPast, false)
    private func quietNow() -> Bool {
        if Date().timeIntervalSince(quietChecked.at) > 5 { quietChecked = (Date(), Quiet.reason() != nil) }
        return quietChecked.on
    }

    /// The session you are in (`sure`) and the ones you may be in (`maybe`, which includes `sure`). In a terminal that is the
    /// agent in the focused cmux surface, herdr pane or Terminal/iTerm2 tab; in the Claude app, the session its window shows.
    /// Where Perch cannot tell (an app it cannot read, a reading gone stale, the Codex app), every live session in that app
    /// is a maybe: it would rather stay quiet about one of them than nudge you about the one you are looking at.
    private func youAreIn() -> (sure: Set<String>, maybe: Set<String>) {
        guard let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return ([], []) }
        if FocusProbe.reads(bid), focus.fresh(for: bid) == nil, hasSessions(in: bid) { focus.poll(app: bid) }
        switch bid {
        case Restorer.claudeApp:
            var id: String?
            switch focus.fresh(for: bid)?.claude {
            case .session(let shown)?: id = shown
            case .some(.none): id = nil   // its window shows no session
            default:
                // Not readable: the app's own record of the session it had in front last (it can lag behind a switch).
                id = DesktopSessions.shared.index().values.compactMap { e in e.focusedAt.map { (e.id, $0) } }.max { $0.1 < $1.1 }?.0
            }
            let hit = Set(projects.filter { $0.desktopSessionId != nil && $0.desktopSessionId == id }.map(\.id))
            if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil {
                let line = "claude app shows \(String(describing: focus.fresh(for: bid)?.claude)) -> \(id ?? "none") in=\(hit.sorted())"
                if line != traced { traced = line; NSLog("Perch in: \(line)") }
            }
            return (hit, hit)
        case Restorer.conductorApp:
            // The workspace in its window is the one you are in; where it cannot be read, any of its workspaces may be.
            let all = Set(projects.filter { $0.conductor != nil }.map(\.id))
            switch focus.fresh(for: bid)?.claude {
            case .session(let workspace)?:
                let here = Set(projects.filter { $0.conductor == workspace }.map(\.id))
                return (here, here)
            case .some(.none): return ([], [])
            default: return ([], all)
            }
        case Restorer.codexApp: return ([], Focus.inCodexApp(projects.filter { $0.conductor == nil && !$0.vscode }))
        case VSCode.bundle:
            // Which extension chat its window shows cannot be read: any of them may be the one in front.
            let r = Focus.inTerminal(projects, app: bid, looking: focus.fresh(for: bid)?.looking ?? .cannotTell)
            traceFocus(bid, r)
            return (r.sure, r.maybe.union(projects.filter(\.vscode).map(\.id)))
        case Restorer.grokBotApp:
            let bots = Focus.inGrokBot(projects)
            if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil {
                let line = "grok bot in front -> maybe \(bots.count) bots"
                if line != traced { traced = line; NSLog("Perch in: \(line)") }
            }
            return ([], bots)
        case Restorer.cursorApp:
            // The Agents window names the chat it shows; where that cannot be read, any of its chats may be the one in front.
            // Terminal sessions in its own terminal are told apart like any terminal's.
            let r = Focus.inTerminal(projects, app: bid, looking: focus.fresh(for: bid)?.looking ?? .cannotTell)
            let chats = projects.filter { $0.app == Agent.cursor.id }
            switch focus.fresh(for: bid)?.claude {
            case .session(let title)?:
                let here = Set(chats.filter { CursorWindow.matches(title, CursorWindow.title(of: $0)) }.map(\.id))
                return (r.sure.union(here), r.maybe.union(here))
            case .some(.none): return (r.sure, r.maybe)
            default: return (r.sure, r.maybe.union(chats.map(\.id)))
            }
        default:
            guard Terminals.keys[bid] != nil else { return ([], []) }
            let r = Focus.inTerminal(projects, app: bid == "com.cmuxterm.app.nightly" ? Terminals.cmux : bid, looking: focus.fresh(for: bid)?.looking ?? .cannotTell)
            traceFocus(bid, r)
            return r
        }
    }
    private let focus = FocusProbe()
    /// Whether there is anything in that app to tell apart: nothing is read for an app that has no session of ours.
    private func hasSessions(in bid: String) -> Bool {
        if bid == Restorer.claudeApp { return projects.contains { $0.desktopSessionId != nil } }
        if bid == Restorer.conductorApp { return projects.contains { $0.conductor != nil } }
        if bid == Restorer.cursorApp, projects.contains(where: { $0.app == Agent.cursor.id }) { return true }
        let app = bid == "com.cmuxterm.app.nightly" ? Terminals.cmux : bid
        return projects.contains { $0.terminal && $0.via == app && $0.spot != nil }
    }
    private var traced = ""
    private func traceFocus(_ bid: String, _ r: (sure: Set<String>, maybe: Set<String>)) {
        guard ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil else { return }
        let line = "\(bid) looking \(focus.fresh(for: bid)?.looking.spots.sorted() ?? []) unknown=\(focus.fresh(for: bid)?.looking.unknown ?? true) sure=\(r.sure.sorted()) maybe=\(r.maybe.sorted()) live=\(projects.compactMap { p in p.spot.map { "\(p.sessionId?.prefix(8) ?? "?") \($0.suffix(12))" } })"
        if line != traced { traced = line; NSLog("%@", "Perch in: \(line)") }   // tmux panes are %N: never part of the format
    }
    /// A second apart while the app in front is one Perch can read, so a switch is seen before anything arrives.
    private func startWatchingFocus() {
        focus.changed = { [weak self] in if self?.machine.phase == .idle { self?.push() } }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                // Also while a card is up: a reading that went stale there would make every session in the app a maybe the moment it closes.
                guard let self, let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, FocusProbe.reads(bid), self.hasSessions(in: bid) else { return }
                self.focus.tick(app: bid)
            }
        }
        RunLoop.main.add(t, forMode: .common)
    }
    /// Command+Option tapped: close whatever is showing, open the question the notch shows on its card, or bring back what
    /// you put away a moment ago, else open the list.
    func chordTap() {
        // Recording a shortcut: the old one does nothing. On the shortcut step of setup, it is the thing to try.
        if recorder != nil { return }
        if machine.phase == .onboarding, onbStep == 3 { shortcutTried = true; shortcutSaved = false; push(); return }
        guard machine.phase == .idle else { send(.dismiss); return }
        if activityCard { activityKey("card"); return }   // what the notch shows (a question, a finish) on its card, with the keyboard
        if !reopen() { toggleSwitcher() }
    }

    /// The card or list you put away in the last few minutes, as you left it: the same session's card, or the list with
    /// what you typed on the same row, and a reply that was open with its words. False when there is nothing to bring back.
    private func reopen(byHover: Bool = false) -> Bool {
        guard let away = putAway else { return false }
        guard let event = away.recall(ids: projects.map(\.id), now: Date()) else { putAway = nil; return false }
        openedByHover = byHover; proactiveOpen = false; openedAt = Date(); leftCardAt = nil; prepareToShow()
        if away.phase == .switcher { listQuery = away.query }
        send(event)
        guard machine.phase != .idle else { return false }
        if machine.phase == .switcher, case .reopen(_, nil) = event { filterChanged() }   // its row has gone: the top one that matches
        if away.replying { openReplyInFront() }
        refreshProjects()
        return true
    }
    func toggleSwitcher() {
        let fromIdle = machine.phase == .idle || machine.phase == .whatsNew
        openedByHover = false; proactiveOpen = false; prepareToShow()
        // Opened from nothing, the list starts on its top row: what needs you, or what you touched last. It opens there in one
        // step: opening on the row chosen last time and then moving to the top sent the page two lists in a row, and after
        // Open Claude the card on screen stayed scrolled to the old row with the choice out of sight above it, so the arrow
        // keys seemed to do nothing.
        if machine.phase == .idle, let top = ListFilter.ordered(projects, "", now: Date()).first { send(.reopen(.switcher, selected: top)) }
        else { send(.openSwitcher); if fromIdle { selectTopRow() } }
        refreshProjects()
    }
    func confirm() { send(.confirm) }
    private func selectTopRow() {
        guard machine.phase == .switcher, let top = ListFilter.ordered(projects, "", now: Date()).first else { return }
        machine.send(.projectsChanged(count: projects.count, selected: top)); push()
    }

    /// The desktop behind snapshots: a wallpaper (Raycast's, for the README) seen from the top of the screen.
    var snapshotWallpaper: NSImage?

    /// Debug: write the web view's current pixels to a PNG, over the wallpaper as the top of this screen shows it.
    /// `top`: keep only that much of the panel from its top edge, in points (the live activity is a strip, not a card).
    func snapshot(to path: String, top: CGFloat? = nil) {
        let cfg = WKSnapshotConfiguration(); cfg.snapshotWidth = NSNumber(value: Double(web.bounds.width) * 2)
        let screen = info.frame.size, panel = NotchGeometry.panelSize, wall = snapshotWallpaper
        web.evaluateJavaScript("window.perch && window.perch.still && window.perch.still()", completionHandler: nil)
        web.takeSnapshot(with: cfg) { image, _ in
            guard let image else { return }
            let size = image.size
            let out = NSImage(size: size)
            out.lockFocus()
            if let wall, wall.size.width > 0 {
                // Scale the wallpaper to fill the screen and take the strip under the panel, centred, a little way down
                // where the colour is: the very top of most wallpapers is dark, and the card is black.
                let k = max(screen.width / wall.size.width, screen.height / wall.size.height)
                let x = ((wall.size.width * k - screen.width) / 2 + (screen.width - panel.width) / 2) / k
                let h = (panel.height + NotchGeometry.overscan) / k
                let top = wall.size.height * 0.2
                wall.draw(in: NSRect(origin: .zero, size: size), from: NSRect(x: x, y: wall.size.height - top - h, width: panel.width / k, height: h), operation: .copy, fraction: 1)
            } else {
                NSColor(calibratedRed: 0.13, green: 0.19, blue: 0.18, alpha: 1).setFill()
                NSRect(origin: .zero, size: size).fill()
            }
            image.draw(in: NSRect(origin: .zero, size: size))
            out.unlockFocus()
            guard let tiff = out.tiffRepresentation, var rep = NSBitmapImageRep(data: tiff) else { return }
            if let top, let cg = rep.cgImage {
                let px = Int(top / (panel.height + NotchGeometry.overscan) * CGFloat(cg.height))
                if let cut = cg.cropping(to: CGRect(x: 0, y: 0, width: cg.width, height: min(px, cg.height))) { rep = NSBitmapImageRep(cgImage: cut) }
            }
            if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
        }
    }

    // MARK: state
    /// A hover opens the card on the display whose notch or tab you hovered; the shortcut and Perch on its own open it
    /// where Show Perch on says.
    private func prepareToShow() {
        guard machine.phase == .idle else { return }
        place(on: openedByHover ? ScreenChooser.current() : ScreenChooser.target())
    }

    // MARK: keeping the project list fresh, off the main thread
    private var refreshing = false
    private var pendingProjects: [Project]?

    /// Reading sessions and running git takes seconds, so it never happens when the card opens.
    func refreshProjects() {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true; refreshAgain = false
        let provider = self.provider
        Task.detached(priority: .utility) { [weak self] in
            let list = provider.parkedProjects()
            await MainActor.run {
                guard let self else { return }
                self.refreshing = false; self.scannedOnce = true
                switch self.machine.phase {
                case .idle: self.install(list)
                case .open, .switcher, .newSession: self.installLive(list)
                case .onboarding, .settings: self.base = list; self.projects = self.decorate(list); self.machine.send(.projectsChanged(count: self.projects.count, selected: 0)); self.push()
                default: self.pendingProjects = list
                }
                if self.openWhenScanned {
                    self.openWhenScanned = false
                    if self.machine.phase == .switcher, !list.isEmpty { self.send(.back) } else { self.push() }
                }
                self.checkStarted()
                if self.refreshAgain { self.refreshAgain = false; self.refreshProjects() }
            }
        }
    }
    private var refreshAgain = false

    // MARK: watching the session folders, so a new message shows up within a moment
    private var fsStream: FSEventStreamRef?
    private var fsPending = false

    private func startWatching() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        // The Claude app's own session records too: switching sessions there rewrites lastFocusedAt, which decides the session
        // you are in (and so what the notch keeps quiet about).
        // Not claude.ai's IndexedDB (Claude tasks and chats): the app writes it all the time while open, so they wait for the timer.
        let paths = [".claude/projects", ".codex/sessions", "Library/Application Support/Claude/claude-code-sessions", ".local/share/opencode", ".pi/agent/sessions", ".omp/agent/sessions", ".local/share/muse/sessions", ".cursor/projects"]
            .map { home.appendingPathComponent($0).path }.filter { FileManager.default.fileExists(atPath: $0) }
        guard !paths.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let me = Unmanaged<NotchController>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { me.sessionFilesChanged() }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        fsStream = stream
    }

    /// A busy session writes many times a second, so refreshes are spaced apart: half a second while a card or the list is up (you
    /// watch it change), three while the notch rests (a scan walks every session folder, and with several agents writing it would
    /// run all the time; live status arrives by hooks, not by this).
    private func sessionFilesChanged() {
        guard !fsPending else { return }
        fsPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + (machine.phase == .idle ? 3.0 : 0.5)) { [weak self] in
            MainActor.assumeIsolated { self?.fsPending = false; self?.refreshProjects() }
        }
    }

    /// New data while the card is up: swap it in, keep the same project selected, and redraw.
    // MARK: what you have seen
    private func isFresh(_ p: Project) -> Bool {
        guard let t = p.lastActive, t > newsSince else { return false }
        // Already in front of you in the Claude app since it changed: you have seen it there. Not when Perch put it there
        // itself to send a reply, with the window behind.
        if let f = p.focusedAt, f.addingTimeInterval(10) >= t,
           !(p.desktopSessionId.flatMap { shownQuietly[$0] }.map { abs(f.timeIntervalSince($0)) < 5 } ?? false) { return false }
        return t.timeIntervalSince1970 > (seen[p.id] ?? 0) + 0.5
    }
    /// Since your last break, or the last day: anything older is history, seen or not.
    private var newsSince: Date { WhileAway.newsSince(now: Date(), lastLeft: lastAway?.since) }
    /// News: changed since you last looked and not still working.
    private func isNews(_ p: Project) -> Bool { isFresh(p) && p.status.kind != "running" }

    private func markSeen(_ p: Project) {
        guard let t = p.lastActive?.timeIntervalSince1970, (seen[p.id] ?? 0) < t else { return }
        seen[p.id] = t
        if seen.count > 300 { seen = Dictionary(uniqueKeysWithValues: seen.sorted { $0.value > $1.value }.prefix(200).map { ($0.key, $0.value) }) }
        Prefs.seen = seen
    }

    /// Sessions from before Perch was installed are not news. The session you are in counts as seen while you are at the Mac.
    private func noteSeen() {
        if !Prefs.seenBaselined { projects.forEach(markSeen); Prefs.seenBaselined = true }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if idle < 60 { let here = youAreIn().sure; projects.filter { here.contains($0.id) }.forEach(markSeen) }
    }

    /// Called on every redraw: a project that stayed on the welcome card for a second has been seen.
    private func trackViewing() {
        let current = machine.phase == .open && projects.indices.contains(machine.selected) ? projects[machine.selected].id : nil
        guard viewing?.id != current else { return }
        if let v = viewing, Date().timeIntervalSince(v.since) >= 1, let p = projects.first(where: { $0.id == v.id }) { markSeen(p) }
        viewing = current.map { ($0, Date()) }
    }

    /// The break the card is about, while you are just back from it.
    private var awaySinceForCard: Date? {
        guard let a = lastAway, Date().timeIntervalSince(a.back) < 15 * 60 else { return nil }
        return a.since
    }

    private func holdUntilQuiet(reminder: Bool, why: String) {
        NSLog("Perch: holding the welcome card, \(why)")
        held = (reminder || (held?.reminder ?? false), Date().addingTimeInterval(3 * 3600))
        guard heldTask == nil else { return }
        heldTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, let h = self.held else { break }
                if Date() > h.until { self.held = nil; break }
                guard self.machine.phase == .idle, Quiet.reason() == nil else { continue }
                // The call is over and you are here: a good moment. It counts as coming back now.
                self.held = nil; self.heldTask = nil
                if let a = self.lastAway { self.lastAway = (a.since, Date()) }
                self.comeBack(proactive: true, reminder: h.reminder)
                return
            }
            self?.heldTask = nil
        }
    }

    private func installLive(_ list: [Project]) {
        base = list
        // While you look at the card or the list, rows keep their places; new ones join at the end.
        let place = Dictionary(projects.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let next = decorate(list).enumerated().sorted { (place[$0.element.id] ?? 1000 + $0.offset) < (place[$1.element.id] ?? 1000 + $1.offset) }.map(\.element)
        guard next != projects else { return }
        let keep = projects.indices.contains(machine.selected) ? projects[machine.selected].id : nil
        // The row you were on has left (a new session pushed the oldest off the list): you are on the one now drawn
        // where it was, not thrown back to the top.
        let now = Date(), slot = ListFilter.ordered(projects, listQuery, now: now).firstIndex(of: machine.selected)
        projects = next
        let shownNow = ListFilter.ordered(next, listQuery, now: now)
        let stand = slot.flatMap { shownNow.isEmpty ? nil : shownNow[min($0, shownNow.count - 1)] }
        machine.send(.projectsChanged(count: next.count, selected: next.firstIndex { $0.id == keep } ?? stand ?? 0))
        noteSeen()
        push()
    }

    private func install(_ list: [Project]) {
        base = list
        projects = decorate(list)
        machine.projectCount = projects.count
        noteSeen()
        push()
    }

    /// Live hook status over the transcript's guess, then what needs you first.
    private func decorate(_ list: [Project]) -> [Project] {
        let now = Date()
        renamed = renamed.filter { $0.value.until > now }
        let withLive = list.map { p -> Project in
            // Renamed a moment ago: the new name until the agent's own record shows it (the Claude app writes it seconds later).
            if let r = renamed[p.id] { if p.topic == r.name || p.name == r.name { renamed[p.id] = nil } else { return SessionManage.retitled(p, r.name) } }
            return p
        }.map { p -> Project in
            let key = p.sessionId ?? p.id
            // A terminal session no process runs: what it asked waits on no one, and does not come back if it is resumed.
            if p.terminal, p.pid == nil, p.sessionId != nil, let l = live[key] { live[key] = l.agentGone() }
            guard let l = live[key], l.holds(for: p) else { return p.agentGone() }
            return p.applying(l).agentGone()
        }.map { p -> Project in
            // Live hooks may have set the status again: a pull request that needs you still does, unless it is at work or asking.
            guard p.prNeeds else { return p }
            var q = p; q.liftForPullRequest(); return q
        }
        let since = newsSince
        let settled = withLive.map { $0.settled(since: since) }
        // Seen: looked at here, or in front of you in the Claude app since it changed. A session that changed since keeps what you saw of it.
        return urgent(Project.movedOn(settled, seen: Project.lastSeen(settled, seen: seen, fresh: isFresh)))
    }

    /// What changed since you looked first: asking you, then finished. Then a question you have seen, what is working, the rest;
    /// newest first in each. A question you already saw never leads over a session that just finished.
    private func urgent(_ list: [Project]) -> [Project] {
        func rank(_ p: Project) -> Int {
            switch p.status.kind { case "attention": isFresh(p) ? 0 : 2; case "running": 3; case "done": isNews(p) ? 1 : 4; default: 4 }
        }
        return list.enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            if ra != rb { return ra < rb }
            return (a.element.lastActive ?? .distantPast, -a.offset) > (b.element.lastActive ?? .distantPast, -b.offset)
        }.map(\.element)
    }

    /// The hooks changed something: redraw from the same scan.
    private func redecorate() {
        if machine.phase == .open || machine.phase == .switcher { installLive(base) }
        else { projects = decorate(base); machine.send(.projectsChanged(count: projects.count, selected: 0)); push() }
    }

    // MARK: hooks
    private func hookEvent(_ e: HookEvent) {
        let before = live[e.sessionId]
        let now = LiveStatus.apply(e, to: before)
        // Requests this event settled (answered in the app, or the turn moved on) let their hooks go.
        for a in before?.asks ?? [] where !now.asks.contains(where: { $0.id == a.id }) { hookServer.release(a.id) }
        live[e.sessionId] = now
        if live.count > 120 { live = Dictionary(uniqueKeysWithValues: live.sorted { $0.value.at > $1.value.at }.prefix(80).map { ($0.key, $0.value) }) }
        if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil { NSLog("Perch hook: \(e.agent) \(e.sessionId.prefix(8)) \(e.kind)") }
        // A session Perch has not listed yet may be new: look again, but not on every tool call of a session it skips on purpose.
        if !base.contains(where: { ($0.sessionId ?? $0.id) == e.sessionId }) {
            if case .toolRan = e.kind {} else { sessionFilesChanged() }
            return
        }
        redecorate()
    }

    private func askWentAway(_ id: String) {
        for (sid, var l) in live where l.asks.contains(where: { $0.id == id }) { l.settle(id, at: Date()); live[sid] = l }
        redecorate()
    }

    /// Allow, deny, or one of a question's options, for the request on the card. The card closes; the agent goes on.
    /// The page says Sent as it goes; an answer that reached nothing (the request was settled or let go a moment before)
    /// makes it say Didn't send instead.
    private func answer(_ choice: String, answers: [String: String]? = nil, at index: Int? = nil) {
        let i = index ?? machine.selected
        guard projects.indices.contains(i), let ask = projects[i].ask, ask.answerable else {
            if projects.indices.contains(i) { notSent(projects[i].id) }
            return
        }
        let p = projects[i]
        // Cursor asks in its own window: the chat is opened and the button of its prompt pressed there.
        if ask.agent == Agent.cursor.id, let chat = p.sessionId {
            let back = whereYouWere(), title = CursorWindow.title(of: p), allow = choice == "allow"
            markSeen(p)
            let onCard = machine.phase != .idle
            send(.dismiss)
            if onCard || putAway?.session == p.id { putAway = nil }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let sent = CursorWindow.answer(chat: chat, title: title, allow: allow)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if !sent { self?.notSent(p.id) }
                        back.restore()
                        self?.refreshProjects()
                    }
                }
            }
            return
        }
        // A Grok Bot bot takes a question's answer as your next message: the choice's words go into its reply box and are sent.
        if ask.agent == Agent.grokbot.id {
            let text = answers.flatMap { $0.values.first } ?? choice
            guard !text.isEmpty else { notSent(p.id); return }
            markSeen(p)
            let onCard = machine.phase != .idle
            if onCard || putAway?.session == p.id { putAway = nil }
            // One of its own choices is pressed in Grok Bot's window, Grok Bot left behind; words of your own (Other), or a
            // window that cannot show the question, go in as your next message, which brings Grok Bot forward.
            // The answer names its question: one meant for another bot's card (the list moved under it) is never pressed here.
            if let qn = ask.questions.first, qn.options.contains(text), answers.map({ $0.keys.contains(qn.text) }) ?? true {
                let bot = p.topic, id = p.id
                send(.dismiss)
                Task.detached(priority: .userInitiated) { [weak self] in
                    let pressed = GrokBotWindow.answer(bot: bot, question: qn.text, choice: text)
                    await MainActor.run { guard let self else { return }; if pressed { self.replying(id); self.refreshProjects() } else { self.pasteReply(text, to: id) } }
                }
                return
            }
            pasteReply(text, to: p.id)
            send(.dismiss)
            return
        }
        hookServer.answer(ask.id, with: answers.map { ask.reply(answers: $0) } ?? ask.reply(choice)) { [weak self] delivered in
            if !delivered { self?.notSent(p.id) }
        }
        if let sid = p.sessionId { live[sid]?.settle(ask.id, at: Date()) }
        markSeen(p)
        let onCard = machine.phase != .idle
        send(.dismiss)
        if onCard || putAway?.session == p.id { putAway = nil }   // answered: nothing to bring back
        redecorate()
    }

    private func notSent(_ id: String) { tellPage("notSent", id) }
    /// A reply went in the background: the card closes into the Sent line. Handed over instead (the session comes forward
    /// to paste into), the line goes without a word.
    private func replying(_ id: String) { tellPage("replying", id) }
    private func replyHanded(_ id: String) { tellPage("replyHanded", id) }
    private func tellPage(_ fn: String, _ id: String) {
        guard let data = try? JSONEncoder().encode(id), let arg = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.perch && window.perch.\(fn)(\(arg))", completionHandler: nil)
    }

    private func startRefreshing() {
        // Switching apps changes which session counts as "the one you are in", so the resting character is re-evaluated.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                // Pick up opens a closed terminal session in the terminal you use.
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != NSRunningApplication.current { self?.lastOtherApp = app }
                if let bid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier {
                    if Terminals.keys[bid] != nil { Prefs.lastTerminal = bid }
                    if FocusProbe.reads(bid), self?.hasSessions(in: bid) == true { self?.focus.poll(app: bid) }
                }
                // Following the active window, the resting notch goes where the app you switched to is.
                if let self, self.machine.phase == .idle, Prefs.showOn == .window { let to = ScreenChooser.rest(); if to !== self.screen { self.place(on: to) } }
                if self?.machine.phase == .idle { self?.push() }
            }
        }
        refreshProjects()
        startWatching()
        // Every 5 seconds while the card is up, every 20 otherwise.
        var tick = 0
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                tick += 1
                if self.machine.phase == .open || self.machine.phase == .switcher || tick % 4 == 0 { self.refreshProjects() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshProjects() }
        }
    }


    /// Moving to another display, the panel would show there what it last drew for the old one until the page draws
    /// again (a frame or two: the notch of the laptop on a display that shows nothing at rest). So it goes see-through,
    /// moves, and shows again once the page has drawn for its new place (`painted`), or after a moment at the latest.
    private var revealToken = 0
    private var revealPending = false
    private func place(on s: NSScreen) {
        let moving = s.frame != info.frame
        if moving, ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil { NSLog("Perch screen: \(s.localizedName), cursor at \(NSEvent.mouseLocation)") }
        screen = s; info = s.screenInfo
        // Hovered stays set while a card you hovered open is up; carried to another display, the resting notch there
        // would show as hovered (and a test build its tab) until the next cursor reading. The hover is the old screen's.
        if moving, tabHot { tabHot = false; web.evaluateJavaScript("window.perch && window.perch.hot(false)", completionHandler: nil) }
        if moving, ready {
            panel.alphaValue = 0
            revealToken += 1; revealPending = true
            let token = revealToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.reveal(token) }
        }
        panel.setFrame(NotchGeometry.panelFrame(for: info), display: true)
    }
    private func reveal(_ token: Int) {
        guard token == revealToken else { return }
        panel.alphaValue = 1
    }

    func send(_ event: NotchEvent) {
        // Pick up does the job and gets out of the way: no success screen.
        if machine.phase == .open || machine.phase == .switcher {
            switch event {
            case .confirm: pickUp(machine.selected); return
            case .choose(let i): pickUp(i); return
            default: break
            }
        }
        let old = machine.phase
        machine.send(event)
        if machine.phase != .settings { setFeedbackOpen(false) }
        if machine.phase != old { phaseChanged(old, machine.phase) }
        push()
    }

    private func pickUp(_ index: Int, then done: @escaping @MainActor (Landing) -> Void = { _ in }) {
        guard projects.indices.contains(index) else { return }
        markSeen(projects[index])
        Restorer.resume(projects[index], then: done)
        let old = machine.phase
        machine.send(.dismiss)
        phaseChanged(old, machine.phase)
        // You went there: nothing to bring back. From the live activity, only if it was the card you put away.
        if old != .idle || putAway?.session == projects[index].id { putAway = nil }
        push()
    }

    private func push() {
        updateReplyKey()
        trackViewing()
        guard ready else { return }
        let away = awaySinceForCard, now = Date()
        let fresh = Set(projects.filter(isFresh).map(\.id))
        let lines = Dictionary(projects.map { p in (p.id, WhileAway.line(kind: p.status.kind, lastActive: p.lastActive, now: now, awaySince: away, fresh: fresh.contains(p.id))) }, uniquingKeysWith: { a, _ in a })
        let snap = UISnapshot(machine: machine, projects: projects, screen: info, timerToken: timerToken, icons: iconsToSend(), allowAutoCollapse: proactiveOpen && !holdOpen && !openedByHover && !snoozeMenuOpen && !replyOpen && !previewOpen && !textSelected,
                          activeId: nil, activeIds: machine.phase == .idle ? youAreIn().maybe.sorted() : [],
                          scanning: !scannedOnce, canSend: AXIsProcessTrusted(), fresh: fresh, lines: lines,
                          onboarding: machine.phase == .onboarding ? onboardingState() : nil,
                          settings: machine.phase == .settings ? settingsState() : nil)
        var sent = snap
        if newComboWorks?() == false { sent.newKeys = [] }
        if machine.phase == .whatsNew, let w = whatsNew {
            // The update that lost Accessibility says so on its own card; once it has, the card turns green when it is back.
            if access.afterUpdate(build: Self.build) { wnCarriedAccess = true }
            sent.whatsNew = .init(version: w.version, headline: w.notes.headline, bullets: w.notes.bullets, access: access.card(carried: wnCarriedAccess)?.rawValue)
        }
        if machine.phase == .idle { sent.access = accessRow() }
        // The list draws its rows in this order, by section; with something typed, only the ones that match.
        if machine.phase == .switcher { sent.query = listQuery; sent.queryCaret = listField.caret; sent.queryAnchor = listField.anchor; sent.shown = ListFilter.ordered(projects, listQuery, now: Date()) }
        if machine.phase == .idle { sent.quiet = quietNow() }
        sent.allowing = waitingReply != nil
        sent.drafts = drafts
        sent.update = updateInfo; sent.canUpdate = canUpdate
        // An update found by itself peeks at a quiet moment, and a Not now is not one: until it is over, only the list says it.
        if Date() < snoozedUntil, sent.update?.peek == true { sent.update?.listOnly = true }
        sent.proactive = proactiveOpen
        if machine.phase == .newSession { sent.newSession = newSessionState() }
        if machine.phase == .switcher, let st = starting, st.fromList, listQuery.isEmpty { pendingRow(st, into: &sent) }
        let askTakesKeys = machine.phase == .open && openedByHover && cardTakesKeys
        if askTakesKeys, !tookKeysForAsk, panel.allowsKey, !panel.isKeyWindow { panel.makeKey() }
        tookKeysForAsk = askTakesKeys
        // Keys in a fixed order: the page tells a change by comparing JSON (What's new, Settings), and JSONEncoder's own order
        // varies from one encode to the next, which redrew the What's new list on every push and threw its scroll back up.
        guard let data = try? Self.encoder.encode(sent), let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.perch && window.perch.apply(\(json))", completionHandler: nil)
        if revealPending { revealPending = false; web.evaluateJavaScript("window.perch && window.perch.painted(\(revealToken))", completionHandler: nil) }
    }

    /// Icons go once per page load. An app missing from them (installed later, or mid-update at launch) is looked for again each minute.
    private var avatarsTried = Set<String>()
    private func iconsToSend() -> [String: String]? {
        // A Grok Bot bot's avatar is drawn once per shape and colour, and sent with the app icons. One that cannot be drawn
        // (no Grok Bot) counts as sent, so it does not make every push look for the icons again.
        let avatars = Set(projects.compactMap(\.avatar).map { "avatar:" + $0 })
        if let keys = iconKeys, avatars.isSubset(of: keys.union(avatarsTried)) {
            guard projects.contains(where: { !keys.contains($0.app) && AppIcons.knows($0.app) }), Date().timeIntervalSince(iconsCheckedAt) > 60 else { return nil }
        }
        iconsCheckedAt = Date()
        var icons = AppIcons.all()
        for key in avatars { avatarsTried.insert(key); if let url = GrokBotAvatars.dataURL(key.dropFirst("avatar:".count)) { icons[key] = url } }
        if let keys = iconKeys, Set(icons.keys) == keys { return nil }
        iconKeys = Set(icons.keys)
        return icons
    }

    private func phaseChanged(_ old: NotchPhase, _ new: NotchPhase) {
        if old != new { stopRecording(); shortcutTried = false; shortcutSaved = false }
        if old == .onboarding { Prefs.onboarded = true; onbTask?.cancel() }
        if old == .whatsNew {
            onWhatsNewKey?(false); whatsNew = nil
            if wnCarriedAccess { access.markSaid(); saveAccess() }   // the card said it: the notch does not say it again
            wnCarriedAccess = false
        }
        if old == .switcher { pendingPicked = false }
        // Preview belongs to the card: leaving it (for the list, say) ends it here too, or its keys would take the list's.
        if old == .open, new != .open { frontForReply(false); previewOpen = false }
        // Done setting up a new session: the app you were in is the one in front again.
        if old == .newSession, new != .newSession {
            if NSApp.isActive, let app = newFrontFrom, !app.isTerminated { app.activate() }
            newFrontFrom = nil; pickBack = nil
        }
        if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil {
            NSLog("Perch phase: \(old) -> \(new)")
            if new == .idle { NSLog("Perch closed by: \(Thread.callStackSymbols.dropFirst(2).prefix(4).joined(separator: " | "))") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in NSLog("Perch key window: \(self?.panel.isKeyWindow ?? false), front app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")") }
        }
        switch new {
        case .idle:
            if old == .open || old == .switcher {
                putAway = PutAway(phase: old, session: projects.indices.contains(machine.selected) ? projects[machine.selected].id : nil,
                                  query: listQuery, replying: replyOpen, at: Date())
            }
            hoverLatched = true; snoozeMenuOpen = false; replyOpen = false; previewOpen = false; manageMode = ""; listQuery = ""; pointerOnCard = false
            // The card shrinks away where it was; the task below takes the panel home once that has played.
            closedAt = Date(); awayForHover = false
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, self.machine.phase == .idle else { return }
                self.place(on: ScreenChooser.rest())
                if let pending = self.pendingProjects { self.pendingProjects = nil; self.install(pending) } else { self.push() }
                self.refreshProjects()
            }
            timer?.cancel(); stopKeys(); panel.allowsKey = false; panel.ignoresMouseEvents = true; textSelected = false
            // The card had the keyboard: hand it back to the app you were in. A key window stays key after it can no
            // longer become key, and the panel never leaves the screen, so step out and back in.
            if panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
        case .open:
            startKeys(); panel.allowsKey = true; panel.ignoresMouseEvents = false; if cardTakesKeys { panel.makeKey() }
            restartTimer()
        case .switcher:
            timer?.cancel()
            startKeys(); panel.allowsKey = true; panel.ignoresMouseEvents = false; if !openedByHover && !proactiveOpen { panel.makeKey() }
        case .onboarding:
            startKeys(); panel.allowsKey = true; panel.ignoresMouseEvents = false; panel.makeKey()
            watchOnboarding()
        case .settings:
            startKeys(); panel.allowsKey = true; panel.ignoresMouseEvents = false; panel.makeKey()
            watchOnboarding()
        case .whatsNew:
            // It opened by itself: no keyboard, so nothing typed behind it lands here. Its key is a global one, only while it shows.
            timer?.cancel(); panel.allowsKey = false; panel.ignoresMouseEvents = false; onWhatsNewKey?(true)
        case .newSession:
            // Asked for, so it takes the keyboard: the prompt is typed here. Perch is the app in front meanwhile, so what
            // pastes into the app in front (Raycast's clipboard history, Paste to Perch) lands in the prompt. Where you were
            // is kept for after (pickBack), as the panel alone never took it from that app.
            timer?.cancel()
            if !NSApp.isActive { newFrontFrom = NSWorkspace.shared.frontmostApplication; if pickBack == nil { pickBack = WhereYouWere.now() }; NSApp.activate(ignoringOtherApps: true) }
            startKeys(); panel.allowsKey = true; panel.ignoresMouseEvents = false; panel.makeKey()
        case .restoring:
            timer?.cancel()
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3.2))
                if !Task.isCancelled { self?.send(.restoreFinished) }
            }
        }
    }


    private func restartTimer() {
        timer?.cancel(); timerToken += 1
        // Only a card Perch opened on its own counts down. One you asked for stays until you are done with it.
        guard machine.autoCollapses, proactiveOpen, !holdOpen, !openedByHover, !snoozeMenuOpen, !replyOpen, !previewOpen, manageMode.isEmpty, !textSelected else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(9))
            if !Task.isCancelled { self?.send(.timeout) }
        }
    }

    // MARK: a new session

    /// A session being started: what was asked for, when, the sessions there were then (the new one is one Perch has not
    /// seen), and how it is going: "starting", "started", "failed", "gone" (its row folding away).
    private struct Starting {
        let choice: NewSession.Choice, folder: String?, prompt: String, at: Date, known: Set<String>, sessionId: String?, fromList: Bool
        /// What its row is called until it is found: your words without the attached files' paths.
        var title = ""
        var state = "starting"
        var found: String?
    }
    private var starting: Starting?
    private var startingTicker: Timer?
    private var pickedFolders: [String] = []

    /// The command line agents on this Mac, looked for where installers put them.
    private static let commands: Set<String> = {
        let home = NSHomeDirectory()
        let dirs = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.claude/local", "\(home)/.opencode/bin"]
        return Set(["claude", "codex", "opencode", "pi", "omp", "muse"].filter { c in dirs.contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(c)") } })
    }()
    private func newChoices() -> [NewSession.Choice] {
        let ws = NSWorkspace.shared
        return NewSession.choices(claudeApp: ws.urlForApplication(withBundleIdentifier: Restorer.claudeApp) != nil,
                                  codexApp: ws.urlForApplication(withBundleIdentifier: Restorer.codexApp) != nil, commands: Self.commands)
    }
    private func newFolders() -> [NewSession.Folder] {
        let found = NewSession.folders(base)
        let picked = pickedFolders.filter { p in !found.contains { $0.path == p } }.map { NewSession.Folder(name: ($0 as NSString).lastPathComponent, path: $0, lastActive: nil) }
        return picked + found
    }

    /// Command+Option+N, or New session in the list.
    func openNewSession() {
        guard machine.phase != .newSession, machine.phase != .onboarding, machine.phase != .settings, recorder == nil else { return }
        if machine.phase == .idle { place(on: ScreenChooser.target()) }
        openedByHover = false; proactiveOpen = false; prepareToShow()
        newLooking = lookingAt()
        send(.openNew)
        refreshProjects()
    }
    /// The session it starts like: the row you were on in the list or the card, else the one in front of you.
    private var newLooking: Project?
    private func lookingAt() -> Project? {
        if machine.phase == .open || machine.phase == .switcher, projects.indices.contains(machine.selected) { return projects[machine.selected] }
        let sure = youAreIn().sure
        return projects.first { sure.contains($0.id) }
    }

    private func newSessionState() -> UISnapshot.NewSession {
        let choices = newChoices(), folders = newFolders(), home = NSHomeDirectory()
        let d = NewSession.defaults(looking: newLooking, lastChoice: Prefs.lastNewChoice, lastFolder: pickedFolders.first ?? Prefs.lastNewFolder, choices: choices, folders: folders)
        let via = Terminals.keys[Terminals.preferred] ?? "terminal"
        return UISnapshot.NewSession(
            apps: choices.map { .init(id: $0.id, app: $0.agent, via: $0.terminal ? via : nil, name: $0.name) },
            projects: folders.map { .init(name: $0.name, path: $0.path, label: $0.path.hasPrefix(home) ? "~" + $0.path.dropFirst(home.count) : $0.path, away: $0.away) },
            agent: d.choice, project: folders.first { $0.path == d.folder }?.name, from: machine.newFrom == .switcher ? "list" : "anywhere",
            terminals: Terminals.installedOpens.compactMap { b in Terminals.keys[b].map { .init(id: $0, name: NSWorkspace.shared.urlForApplication(withBundleIdentifier: b)?.deletingPathExtension().lastPathComponent ?? $0) } },
            terminal: via)
    }

    /// Choose a folder…: the Mac's own picker. The folder becomes the session's, and the card goes on to the prompt.
    private var pickingUntil = Date.distantPast
    /// Where you were before the picker made Perch the app in front: where a session started after it puts you back.
    private var pickBack: WhereYouWere?
    /// While a reply is open Perch is the app in front, as for a new session, so a launcher's paste lands in the field.
    /// Where you were is from before that, for whatever puts you back after the reply goes.
    private var replyFrontFrom: NSRunningApplication?, replyBack: WhereYouWere?
    /// The reply field closes as its words go, a moment before they are sent: where you were stays known for a few seconds.
    private var replyLeft: (back: WhereYouWere, at: Date)?
    private func whereYouWere() -> WhereYouWere {
        if let replyBack { return replyBack }
        if let left = replyLeft, Date().timeIntervalSince(left.at) < 3 { return left.back }
        let now = WhereYouWere.now()
        // Opened with its shortcut, Perch itself is in front: you were in the app before it.
        if now.app == NSRunningApplication.current, let other = lastOtherApp, !other.isTerminated { return WhereYouWere(app: other, window: nil) }
        return now
    }
    /// The last app other than Perch to come forward.
    private var lastOtherApp: NSRunningApplication?
    /// Perch came forward for the open reply (or feedback), so closing it gives the front back. False while the reply is
    /// typed into the key panel with the app in front still the one you were in.
    private var replyActivated = false
    /// `quiet`: the reply field takes the keyboard in the non-activating panel, and the app you were in stays in front. Only
    /// when the panel does not become key does Perch come forward after all. Feedback's file picker needs Perch in front, so
    /// it is not quiet. `PERCH_REPLY_ACTIVATE=1` brings back coming forward for every reply.
    private func frontForReply(_ on: Bool, quiet: Bool = false) {
        if on {
            guard !NSApp.isActive else { return }
            replyFrontFrom = NSWorkspace.shared.frontmostApplication; replyBack = WhereYouWere.now(); replyActivated = false
            if quiet && ProcessInfo.processInfo.environment["PERCH_REPLY_ACTIVATE"] == nil {
                panel.makeKey()
                // A panel that is not key by now has not taken the keyboard: then, and only then, come forward.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.replyOpen || !self.manageMode.isEmpty, self.replyFrontFrom != nil, !self.replyActivated, !self.panel.isKeyWindow else { return }
                        NSLog("Perch: the reply panel did not become key; coming forward")
                        self.activateForReply()
                    }
                }
                return
            }
            activateForReply()
        } else {
            guard replyFrontFrom != nil else { return }
            // Only give the front back when Perch took it: otherwise the app you were in never left.
            if replyActivated, NSApp.isActive, let app = replyFrontFrom, !app.isTerminated { app.activate() }
            replyLeft = replyBack.map { ($0, Date()) }
            replyFrontFrom = nil; replyBack = nil; replyActivated = false
        }
    }
    private func activateForReply() {
        replyActivated = true
        let from = replyFrontFrom
        // macOS lets an app come forward by itself only right after its own shortcut; a key in the panel is not that.
        // Asked through Launch Services, as opening it from Finder would, it does come forward (Perch shows nothing
        // when opened again).
        NSApp.activate(ignoringOtherApps: true)
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true; cfg.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if self.replyOpen || !self.manageMode.isEmpty || self.feedbackOpen { self.panel.makeKey() }
                // The field closed while Launch Services was still bringing Perch forward: give the front back.
                else if NSApp.isActive, let app = from, !app.isTerminated { app.activate() }
            } }
        }
    }
    /// The app in front when a new session was opened, given the front back when it closes.
    private var newFrontFrom: NSRunningApplication?
    private func chooseFolder() {
        if pickBack == nil { pickBack = WhereYouWere.now() }
        pickingUntil = .distantFuture
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false; p.prompt = "Choose"
        p.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        NSApp.activate(ignoringOtherApps: true)
        p.begin { [weak self] r in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pickingUntil = Date().addingTimeInterval(1.5)
                NSApp.activate(ignoringOtherApps: true); self.panel.makeKey()
                guard r == .OK, let url = p.url else { return }
                self.pickedFolders.removeAll { $0 == url.path }; self.pickedFolders.insert(url.path, at: 0)
                self.panel.makeKey(); self.push()
                let name = url.lastPathComponent.replacingOccurrences(of: "'", with: "\\'"), path = url.path.replacingOccurrences(of: "'", with: "\\'")
                self.web.evaluateJavaScript("window.perch && window.perch.newPicked('\(name)', '\(path)')", completionHandler: nil)
            }
        }
    }

    /// Return on the prompt. It goes back to the list it came from, or folds into one line (after the words have flown in);
    /// Command+Return goes to the new session instead. The app or terminal is driven off the main thread.
    private func startNewSession(_ id: String, folder: String?, prompt: String, title: String? = nil, go: Bool, close: Double, terminal key: String? = nil) {
        guard let choice = newChoices().first(where: { $0.id == id }) else { return }
        // Where a command line agent opens (the Where step): it becomes the terminal you used last, which the start, the row
        // being started and Return on it all go by.
        if choice.terminal, let key, let bundle = Terminals.installedOpens.first(where: { Terminals.keys[$0] == key }) { Prefs.lastTerminal = bundle }
        Prefs.lastNewChoice = id; if let folder { Prefs.lastNewFolder = folder }
        Clipboard.letGo(prompt)
        let sid = choice.terminal && (choice.agent == "claude" || choice.agent == "pi") ? UUID().uuidString.lowercased() : nil
        let fromList = machine.newFrom == .switcher && !go
        let back = pickBack ?? WhereYouWere.now(); pickBack = nil
        starting = Starting(choice: choice, folder: folder, prompt: prompt, at: Date(), known: Set(base.map(\.id)), sessionId: sid, fromList: fromList, title: title.flatMap { $0.isEmpty ? nil : $0 } ?? prompt)
        if go { send(.dismiss) }
        else if fromList { send(.started) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + close) { [weak self] in if self?.machine.phase == .newSession { self?.send(.started) } } }
        DispatchQueue.global(qos: .userInitiated).async {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.startingTicker?.invalidate()
                    self.startingTicker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshProjects() } }
                }
            }
            let sent = NewSessionStarter.start(choice, folder: folder, prompt: prompt, sessionId: sid, needsYou: { [weak self] in
                MainActor.assumeIsolated { self?.startingAsks() }
            }, declined: { [weak self] in
                // Cancel in the app: it will not start, so the line says so now rather than after the long wait.
                MainActor.assumeIsolated { if self?.starting?.state == "confirm" { self?.finishStarting(false) } }
            })
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Started and staying: back to where you were (the app or terminal came forward for it), unless it asked you something there.
                    if sent, !go, self.starting?.state != "confirm" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + (choice.terminal ? 0.8 : 0.2)) {
                            back.restore()
                            // still on the list: it takes the keyboard back from them
                            if self.machine.phase == .switcher { self.panel.makeKey() }
                        }
                    }
                    // Not sent: it may still begin (you pressed Send yourself), so the scan keeps looking until it gives up.
                    self.refreshProjects()
                }
            }
        }
    }

    /// Return on the row of a session being started: the app or terminal it starts in comes forward (to confirm the folder
    /// there, or watch it begin), and the list makes way for it.
    private func showStarting() {
        guard let st = starting else { return }
        let bundle = st.choice.terminal ? Terminals.preferred : st.choice.agent == "codex" ? Restorer.codexApp : Restorer.claudeApp
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { return }
        pendingPicked = false
        send(.dismiss); putAway = nil
        app.activate()
    }

    /// The app asks you to trust the folder: the notch says to confirm there, and the wait is longer.
    private func startingAsks() {
        guard starting?.state == "starting" else { return }
        starting?.state = "confirm"
        let app = starting?.choice.agent == "codex" ? "Codex" : "Claude"
        web.evaluateJavaScript("window.perch && window.perch.newStarted('confirm', '\(app)')", completionHandler: nil)
        // Started from the list: the app now has the keyboard and waits for you, so the list must not look as if it still
        // listens. It folds into the line that says to confirm there, as a session started from anywhere does.
        if machine.phase == .switcher, starting?.fromList == true { pendingPicked = false; send(.dismiss); putAway = nil }
        push()
    }

    /// After each scan: is the new session there yet? Given up after a while.
    private func checkStarted() {
        guard let st = starting, st.state == "starting" || st.state == "confirm" else { return }
        if let p = NewSession.started(in: base, choice: st.choice, folder: st.folder, since: st.at, known: st.known, sessionId: st.sessionId, anyFolder: st.state == "confirm") {
            starting?.found = p.id
            if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil { NSLog("Perch new session: found \(p.id) in \(p.cwd ?? "-")") }
            finishStarting(true)
        } else if Date().timeIntervalSince(st.at) > (st.state == "confirm" ? 150 : NewSession.waits) { finishStarting(false) }
    }
    private func finishStarting(_ ok: Bool) {
        guard starting?.state == "starting" || starting?.state == "confirm" else { return }
        startingTicker?.invalidate(); startingTicker = nil
        starting?.state = ok ? "started" : "failed"
        if !ok { NSLog("Perch: the new session did not show up"); if let t = starting?.prompt { Clipboard.keep(t) } }
        // You were on its row: once it is a real row, you are on that one.
        if ok, pendingPicked, let id = starting?.found, let i = projects.firstIndex(where: { $0.id == id }) {
            pendingPicked = false; machine.send(.projectsChanged(count: projects.count, selected: i))
        }
        web.evaluateJavaScript("window.perch && window.perch.newStarted(\(ok))", completionHandler: nil)
        push()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            guard let self else { return }
            if ok { self.starting = nil; self.push(); return }
            self.starting?.state = "gone"; self.push()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.starting = nil; self?.pendingPicked = false; self?.push() }
        }
    }

    /// In the list: a row for the session from the moment you press Return, at the top of Today. Once the scan finds it,
    /// its real row says Started instead.
    /// The row you are on in the list is the one being started: the arrows reach it like any other, Return brings
    /// forward the app it starts in (where it may ask you to confirm), and it has no details.
    private var pendingPicked = false
    /// Whether the list shows a row for a session being started, and before which listed session (nil: at the end).
    private var pendingSlot: (shown: Bool, before: Int?) {
        guard machine.phase == .switcher, let st = starting, st.fromList, listQuery.isEmpty, st.state != "started" else { return (false, nil) }
        let shown = ListFilter.ordered(projects, listQuery, now: Date())
        return (true, shown.first { ListFilter.section(projects[$0], now: Date()) != .needsYou })
    }
    private func pendingRow(_ st: Starting, into sent: inout UISnapshot) {
        if st.state == "started" {
            if let id = st.found, let i = sent.projects.firstIndex(where: { $0.id == id }) { sent.projects[i].pending = "started" }
            return
        }
        let folder = st.folder.map { ($0 as NSString).lastPathComponent } ?? "No project"
        let row = UISnapshot.UIProject(id: "new-session", name: folder, branch: nil, away: "0m", at: "", headline: "", context: "", next: "", topic: st.title, app: st.choice.agent,
                                       attention: false, fresh: false, line: "", status: .init(kind: "running", text: "Starting", app: st.choice.agent), steps: [], ask: nil, now: nil,
                                       via: st.choice.terminal ? Terminals.keys[Terminals.preferred] ?? "terminal" : nil, host: nil, opens: nil, section: "Today", said: nil, asked: nil, askedLast: false, pending: st.state)
        sent.projects.append(row)
        var shown = sent.shown ?? Array(0..<(sent.projects.count - 1))
        let at = shown.firstIndex { sent.projects[$0].section != "Needs you" } ?? shown.count
        shown.insert(sent.projects.count - 1, at: at)
        sent.shown = shown
        if pendingPicked { sent.selected = sent.projects.count - 1 }
    }

    // MARK: web view
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ready = true; iconKeys = nil; push() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { NSLog("Perch: web load failed: \(error)") }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "confirm": send(.confirm)
        case "flip": send(.next)
        case "answer":
            if let a = body["answers"] as? [String: String] { answer("", answers: a) }
            else if let c = body["choice"] as? String { answer(c) }
        case "pick":
            guard let i = body["index"] as? Int else { break }
            if i == projects.count, pendingSlot.shown { pendingPicked = true; push() } else { pendingPicked = false; send(.select(i)) }
        case "details": if let i = body["index"] as? Int { send(.show(i)) }
        case "hooks":
            let on = body["on"] as? Bool ?? true
            for agent in HookInstaller.agents where (Prefs.enabledSources.contains(agent) && (["claude", "codex"].contains(agent) || AgentPresence.installed(.of(agent)))) || !on {
                do { if on { try HookInstaller.install(agent) } else { try HookInstaller.uninstall(agent) } }
                catch { NSLog("Perch: hooks for \(agent): \(error.localizedDescription)") }
            }
            push()
        case "dismiss": send(.dismiss)
        case "whatsnew": whatsNewDone()
        case "snooze": snooze(body["when"] as? String ?? "30m")
        case "replyMenu":
            replyOpen = body["open"] as? Bool ?? false
            if replyOpen { previewOpen = false }
            if replyOpen { timer?.cancel(); frontForReply(true, quiet: true); panel.makeKey() } else { restartTimer(); cancelWaiting(); frontForReply(false) }
            push()
        case "previewMenu":
            previewOpen = body["open"] as? Bool ?? false
            if previewOpen { timer?.cancel(); panel.makeKey() } else { restartTimer() }
            push()
        case "copy":
            guard let t = body["text"] as? String, !t.isEmpty else { break }
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string)
        case "reply": if let t = body["text"] as? String { reply(t, closeAfter: body["close"] as? Double ?? 0.78) }
        case "draft": if let id = body["id"] as? String { drafts[id] = (body["text"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        case "manageMenu": manageMenuChanged(body["mode"] as? String ?? "")
        case "manage": manage(body)
        case "snoozeMenu":
            snoozeMenuOpen = body["open"] as? Bool ?? false
            if snoozeMenuOpen { timer?.cancel() } else { restartTimer() }
            push()
        case "switcher": send(.openSwitcher)
        case "newSession":
            switch body["action"] as? String {
            case "start": if let a = body["agent"] as? String, let t = body["prompt"] as? String { startNewSession(a, folder: (body["folder"] as? String).flatMap { $0.isEmpty ? nil : $0 }, prompt: t, title: body["title"] as? String, go: body["go"] as? Bool ?? false, close: body["close"] as? Double ?? 0.3, terminal: body["terminal"] as? String) }
            case "chooseFolder": chooseFolder()
            default: openNewSession()
            }
        case "back": send(.back)
        case "onb": if let a = body["action"] as? String { onboardingAction(a) }
        case "access":
            // Allow (the notch row or What's new): the same as Settings' Allow, and the row waits for the switch. Said: it folded or Later.
            if body["action"] as? String == "allow" { access.allow(); onboardingAction("accessibility") }
            else if body["action"] as? String == "said" { access.markSaid(); saveAccess(); push() }
        case "shortcut": if let a = body["action"] as? String { shortcutAction(a) }
        case "settings": PullRequestState.shared.refreshAvailability(force: true) { [weak self] in self?.push() }
            if machine.phase == .idle { place(on: ScreenChooser.target()); proactiveOpen = false; openedByHover = false }; send(.openSettings)
        case "feedbackOpen": setFeedbackOpen(body["open"] as? Bool ?? false)
        case "feedback":
            let info = body["info"] as? Bool ?? true
            FeedbackSender.send(text: body["text"] as? String ?? "", email: body["email"] as? String ?? "", paths: body["files"] as? [String] ?? [],
                                version: info ? UISnapshot.appVersion : nil, macOS: info ? UISnapshot.macOSVersion : nil) { [weak self] ok in
                self?.web.evaluateJavaScript("window.perch && window.perch.feedbackSent(\(ok))", completionHandler: nil)
            }
        case "feedbackMail":
            // Mail comes forward with the message; Perch steps aside
            let info = body["info"] as? Bool ?? true
            FeedbackSender.mail(text: body["text"] as? String ?? "", paths: body["files"] as? [String] ?? [],
                                version: info ? UISnapshot.appVersion : nil, macOS: info ? UISnapshot.macOSVersion : nil)
            // Mail is in front now with the message: the app you were in is not brought back over it
            replyFrontFrom = nil; replyBack = nil; replyActivated = false; feedbackOpen = false; send(.dismiss)
        case "feedbackAttach": chooseFiles()
        case "setting":
            if let key = body["key"] as? String {
                if key == "idleMinutes", let v = body["value"] as? Int, [0, 10, 20, 60].contains(v) { Prefs.idleMinutes = v; onIdleMinutesChanged?(v) }
                if key == "questionSeconds", let v = body["value"] as? Int, [30, 60, 300].contains(v) { Prefs.questionSeconds = v }
                if key == "hoverExternal", let on = body["value"] as? Bool { Prefs.hoverExternal = on }
                if key == "charAtNotch", let on = body["value"] as? Bool { Prefs.charAtNotch = on }
                if key == "showOn", let raw = body["value"] as? String {
                    let choice = ShowOn(raw: raw)
                    Prefs.showOn = choice
                    if case .display(let id) = choice { Prefs.showOnName = NSScreen.screens.first { $0.displayID == id }?.localizedName ?? Prefs.showOnName } else { Prefs.showOnName = nil }
                }
                if key == "login", let on = body["value"] as? Bool { setLaunchAtLogin(on) }
                // Pull requests: Show (the marks) and Checks (GitHub's word). Checks on shows them too.
                if key == "showPullRequests", let on = body["value"] as? Bool { Prefs.prShow = on; refreshProjects() }
                if key == "pullRequests", let on = body["value"] as? Bool {
                    Prefs.prChecks = on; if on { Prefs.prShow = true; PullRequestState.shared.refreshAvailability(force: true) { [weak self] in self?.push() } }
                    refreshProjects()
                }
                push()
            }
        case "onbOpen":
            let step = body["step"] as? Int ?? 0
            recordingFor = body["which"] as? String == "new" ? "new" : "open"
            if body["only"] as? Bool == true, machine.phase == .settings {
                // Changing the character is a page inside Settings: it opens in place and Done goes back.
                onbStep = step; onbOnly = true; onbBackToSettings = true
                send(.openOnboarding)
                // The shortcut page opens listening: nothing to press first.
                if step == 3 { shortcutAction("record") }
            } else {
                send(.dismiss)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.startOnboarding(step: step) }
            }
        case "openpr":
            // A pull request's mark opens it on GitHub, in your browser. Only an https address on a GitHub host is ever opened.
            if let s = body["url"] as? String, PullRequests.isGitHub(s), let u = URL(string: s) { NSWorkspace.shared.open(u) }
        case "quit": NSApp.terminate(nil)
        case "update": if let a = body["action"] as? String { onUpdateAction?(a) }
        case "menuIcon":
            if let s = body["png"] as? String, let comma = s.firstIndex(of: ","), let data = Data(base64Encoded: String(s[s.index(after: comma)...])),
               let image = NSImage(data: data) {
                image.size = NSSize(width: 18, height: 18); image.isTemplate = true
                onMenuIcon?(image)
            }
        case "source":
            if let id = body["id"] as? String, let on = body["enabled"] as? Bool, Prefs.placeIds.contains(id) {
                var off = Prefs.placesOff
                if on { off.remove(id) } else { off.insert(id) }
                Prefs.placesOff = off
                // Off means nothing held there: the agent's own prompt takes over. VS Code's are let go before a scan lists them too.
                for p in base where !on && RealSessionProvider.inPlaceOff(p, off: off) {
                    let sid = p.sessionId ?? p.id
                    for a in live[sid]?.asks ?? [] { hookServer.release(a.id); live[sid]?.settle(a.id, at: Date()) }
                }
                if !on && id == "vscode" {
                    hookServer.releaseVSCode { [weak self] ids in
                        guard let self else { return }
                        for a in ids { for sid in self.live.keys { self.live[sid]?.settle(a, at: Date()) } }
                        self.push()
                    }
                }
                refreshProjects(); push()
            } else if let id = body["id"] as? String, let on = body["enabled"] as? Bool {
                var set = Prefs.enabledSources
                if on { set.insert(id) } else { set.remove(id) }
                Prefs.enabledSources = set
                refreshProjects(); push()
            }
        case "notify":
            if let kind = body["kind"] as? String, let on = body["enabled"] as? Bool {
                Prefs.notifyOff = NotifyKinds.toggled(Prefs.notifyOff, kind: kind, enabled: on)
                push()
            }
        case "character":
            if let shape = body["shape"] as? String { Prefs.shape = shape }
            if let color = body["color"] as? String { Prefs.color = color }
        case "choose": if let i = body["index"] as? Int { send(.choose(i)) }
        case "painted": if let t = body["token"] as? Int { reveal(t) }
        case "size":
            if let w = body["width"] as? Double, let h = body["height"] as? Double { contentSize = CGSize(width: w, height: h) }
            let m = body["menu"] as? [Double] ?? []
            menuBox = m.count == 4 ? CGRect(x: m[0], y: m[1], width: m[2], height: m[3]) : nil
        case "activity":
            let wasShowing = activityMode != ""
            activityMode = body["mode"] as? String ?? ""
            activityCard = body["card"] as? Bool ?? false
            // Following the active window, an activity that just arrived goes where that window is now: it may have
            // moved, or another of the same app's windows come forward, since the app last switched.
            if !wasShowing, activityMode != "", Prefs.showOn == .window, machine.phase == .idle, !awayForHover {
                let to = ScreenChooser.rest(); if to !== screen { place(on: to); push() }
            }
            if let w = body["width"] as? Double, let h = body["height"] as? Double { activitySize = CGSize(width: w, height: h) }
            if !activityTakesPointer { hoverLatched = true }   // what it folds to under the cursor is not a hover
            onActivityKeys?(body["keys"] as? [String] ?? [])
        case "activityOpen":
            if let id = body["id"] as? String { openCard(for: id, reply: body["reply"] as? Bool ?? false, preview: body["preview"] as? Bool ?? false) }
        case "activityPick":
            if let id = body["id"] as? String, machine.phase == .idle, let i = projects.firstIndex(where: { $0.id == id }) { pickUp(i) }
        case "activityAnswer":
            if let id = body["id"] as? String, let i = projects.firstIndex(where: { $0.id == id }) {
                if let a = body["answers"] as? [String: String] { answer("", answers: a, at: i) } else if let c = body["choice"] as? String { answer(c, at: i) }
            }
        case "activitySeen":
            if let id = body["id"] as? String, let p = projects.first(where: { $0.id == id }) { markSeen(p); push() }
        case "marked": listMarked = body["on"] as? Bool ?? true
        case "hand":
            let wasText = textCursor
            handCursor = body["on"] as? Bool ?? false
            textCursor = body["text"] as? Bool ?? false
            if !handCursor, !textCursor, !panel.isKeyWindow || wasText { NSCursor.arrow.set() }
        case "selected":
            // Selected with a press, which gives the card the keyboard; if it did not, it takes it now, for Command+C.
            textSelected = body["on"] as? Bool ?? false
            if textSelected, machine.phase != .idle, panel.allowsKey, !panel.isKeyWindow { panel.makeKey() }
            restartTimer(); push()
        case "log": NSLog("Perch UI: \(body["text"] ?? "")")
        default: break
        }
    }

    /// "Not now": hide the card and bring it back later (30 minutes, 2 hours, or 9 in the morning), unless you come back to it yourself first.
    /// The More popup opened, changed (rename, a question) or closed. While it is up the card stays and Perch is in front, as for
    /// a reply, so its keys and its field work.
    private func manageMenuChanged(_ mode: String) {
        let was = !manageMode.isEmpty
        manageMode = mode
        if !mode.isEmpty {
            timer?.cancel()
            if !was, !replyOpen { frontForReply(true, quiet: true) }
            panel.makeKey()
        } else if was {
            restartTimer()
            if !replyOpen { frontForReply(false) }
        }
        push()
    }

    /// Rename, archive or delete the session `id`, the way its agent allows (`SessionManager`), off the main thread. The card then
    /// says how it went, and archived or deleted sessions leave the list at once instead of after the next scan.
    private func manage(_ body: [String: Any]) {
        guard !manageBusy, let a = (body["action"] as? String).flatMap(ManageAction.init(rawValue:)), let id = body["id"] as? String,
              let p = projects.first(where: { $0.id == id }), SessionManage.actions(for: p).contains(a) else { return }
        let name = (body["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if a == .rename, name?.isEmpty != false { return }
        manageBusy = true
        manageHadKeys = panel.isKeyWindow
        Task.detached(priority: .userInitiated) { [weak self] in
            let r = SessionManager.perform(a, on: p, name: name)
            await MainActor.run { self?.managed(a, p, r, name: name) }
        }
    }
    private func managed(_ a: ManageAction, _ p: Project, _ r: Result<Void, SessionManager.Failure>, name: String? = nil) {
        manageBusy = false
        // The Claude app's route brings Claude forward and then the app you were in, which leaves the list or card without the
        // keyboard it had: it takes it back, so Up, Down and Command+K keep working.
        if manageHadKeys, machine.phase != .idle, !panel.isKeyWindow { panel.makeKey() }
        let say: String, failed: Bool
        switch r {
        case .failure(let f): say = "Couldn't \(a.rawValue) it: \(f.why)"; failed = true
        case .success:
            failed = false
            say = a == .rename ? "Renamed" : a == .archive ? "Archived" : "Deleted"
            if a == .rename, let name {
                renamed[p.id] = (name, Date().addingTimeInterval(40))
                projects = decorate(base)
                // The Claude app writes the new title into its own record a few seconds after: read it again then.
                if p.desktopSessionId != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.refreshProjects() } }
            }
            if a != .rename {
                base.removeAll { $0.id == p.id }
                projects = decorate(base)
                machine.send(.projectsChanged(count: projects.count, selected: 0))
                if machine.phase == .open { send(projects.isEmpty ? .dismiss : .openSwitcher) }
            }
            refreshProjects()
        }
        push()
        // Shown in the card or list when it is open (the character's word only shows at rest), as JSON so no text can break the call.
        if let data = try? JSONEncoder().encode(say), let text = String(data: data, encoding: .utf8) {
            web.evaluateJavaScript("window.perch && window.perch.managed(\(text), \(failed))", completionHandler: nil)
        }
    }

    private func snooze(_ when: String) {
        let seconds: Double
        switch when {
        case "2h": seconds = 2 * 3600
        case "tomorrow":
            let cal = Calendar.current
            let next = cal.nextDate(after: Date(), matching: DateComponents(hour: 9, minute: 0), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(12 * 3600)
            // "Tomorrow" means tomorrow even when it is 5 AM now.
            let tomorrow = cal.isDateInToday(next) ? cal.date(byAdding: .day, value: 1, to: next) ?? next : next
            seconds = max(60, tomorrow.timeIntervalSinceNow)
        default: seconds = snoozeSeconds
        }
        send(.dismiss); putAway = nil
        snoozeTask?.cancel()
        snoozedUntil = Date().addingTimeInterval(seconds)
        snoozeTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self.snoozedUntil = .distantPast
            if self.machine.phase == .idle { self.comeBack(proactive: true, reminder: true) }
        }
    }

    /// Answers Claude or Codex without typing in its window: the exact session opens and the reply is pasted and sent.
    /// It is typed only when Perch knows the focused input belongs to that session; otherwise, and without Accessibility,
    /// the reply stays on the clipboard for you to paste. When it was typed, your clipboard is put back.
    /// `closeAfter`: when the card closes after a terminal reply, so the send animation lands first (the page says).
    /// `pid`: the session to answer, when it is not the one on the card.
    private func reply(_ text: String, to pid: String? = nil, closeAfter: Double = 0.78) {
        guard let i = projectIndex(pid) else { return }
        Clipboard.letGo(text)
        // A terminal session takes the words straight into its tab, and you stay where you are. A closed one opens again
        // with your words as its first message. Only a terminal Perch cannot type into falls back to pasting.
        let p = projects[i]
        drafts[p.id] = nil   // on its way; a fallback leaves it on the clipboard
        if p.terminal, let cwd = p.cwd, let id = p.sessionId {
            let agent = p.app, line = text.replacingOccurrences(of: "\n", with: " "), pid = p.pid
            let sentAt = Date(), back = whereYouWere()
            // The agents already known to run another session: one in this folder that is not may be running this one.
            let claimed = Set(projects.compactMap { $0.id == p.id ? nil : $0.pid })
            markSeen(p)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let live = LiveSessions.all()
                // Never typed into a process that has since moved to another session (Oh My Pi's /new): that would answer it.
                let hit = live.first { $0.pid == pid && $0.agent == agent && LiveSessions.runs($0, id, sure: true) } ?? live.first { $0.agent == agent && $0.argv.contains(id) && LiveSessions.runs($0, id, sure: true) }
                var done = false, unsure = false
                if let hit { done = Terminals.type(line, into: hit) }
                else if live.contains(where: { $0.agent == agent && $0.cwd == cwd && !claimed.contains($0.pid) }) {
                    // It may still run there under a name Perch could not tie to it: opening it again would start a second
                    // copy, and typing into that one could answer another session. Your words wait on the clipboard.
                    unsure = true
                } else if !Agent.of(agent).resumeTakesPrompt {
                    // Not running, and its resume takes no words (Muse): it opens again, your words wait on the clipboard.
                    _ = Restorer.reopen(agent: agent, session: id, cwd: cwd, command: Agent.of(agent).resume(id))
                    unsure = true
                } else {
                    // Not running: it opens again where it last ran, with your words as its first message.
                    _ = Restorer.reopen(agent: agent, session: id, cwd: cwd, command: Agent.of(agent).resume(id, prompt: line))
                    done = true
                    // It carries on in its new tab; you go back to what you were doing.
                    Thread.sleep(forTimeInterval: 1.5)
                    DispatchQueue.main.async { back.restore() }
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if unsure {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                            NSLog("Perch: reply left on the clipboard (an agent in \(cwd) may be running this session)")
                            self.replyHanded(p.id)
                            if self.machine.phase == .open { let old = self.machine.phase; self.machine.send(.dismiss); self.phaseChanged(old, self.machine.phase); self.putAway = nil; self.push() }
                            self.say("Reply copied"); return
                        }
                        guard done else { self.pasteReply(text, to: p.id, back: back); return }
                        // The words are already in the terminal; the card closes once they have flown into the notch,
                        // into the line that says Sent.
                        self.replying(p.id)
                        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, closeAfter - Date().timeIntervalSince(sentAt))) {
                            guard self.machine.phase == .open else { return }
                            let old = self.machine.phase; self.machine.send(.dismiss); self.phaseChanged(old, self.machine.phase); self.putAway = nil; self.push()
                        }
                    }
                }
            }
            return
        }
        // An app session needs Accessibility: Send asks for it first and holds the words (Allow and send).
        if !AXIsProcessTrusted() { waitForAccess(text, for: p); return }
        // A session in the Claude app takes the words in the background: its window never comes forward.
        if p.app == "claude", let id = p.desktopSessionId {
            let cli = p.sessionId, topic = p.topic, back = whereYouWere()
            markSeen(p)
            // The card closes into Sent at once; if the composer cannot take it, the line goes and the session comes forward.
            replying(p.id)
            let old = machine.phase; machine.send(.dismiss); phaseChanged(old, machine.phase); putAway = nil; push()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let titles = [cli.flatMap { DesktopSessions.shared.index()[$0]?.title }, topic].compactMap { $0 }
                let r = ClaudeComposer.send(text, to: id, titles: titles)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if r.sent { self.shownQuietly[id] = Date() } else { self.replyHanded(p.id); self.pasteReply(text, to: p.id, claudeShown: r.shown, back: back, send: !r.draft) }
                    }
                }
            }
            return
        }
        // A chat in Cursor takes the words in the background when Cursor runs: its window never comes forward. Otherwise, or when
        // that cannot be done, the words are pasted (Cursor comes forward for it).
        if p.app == Agent.cursor.id, let chat = p.sessionId, !CursorWindow.title(of: p).isEmpty,
           !NSRunningApplication.runningApplications(withBundleIdentifier: CursorApp.bundle).isEmpty {
            let title = CursorWindow.title(of: p)
            markSeen(p)
            replying(p.id)
            let old = machine.phase; machine.send(.dismiss); phaseChanged(old, machine.phase); putAway = nil; push()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let r = CursorWindow.reply(text, chat: chat, title: title)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if r == .unsure {
                            // The words may still be in Cursor's prompt: nothing pastes or sends them again.
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                            NSLog("Perch: reply left on the clipboard (Cursor's prompt may still hold it)")
                            self.replyHanded(p.id); self.say("Reply copied"); return
                        }
                        if r != .sent { self.replyHanded(p.id); self.pasteReply(text, to: p.id, send: r != .draft) }
                    }
                }
            }
            return
        }
        pasteReply(text, to: p.id)
    }
    private func projectIndex(_ pid: String?) -> Int? {
        if let pid { return projects.firstIndex { $0.id == pid } }
        return projects.indices.contains(machine.selected) ? machine.selected : nil
    }

    /// Allow and send: asks for Accessibility the way Settings does and holds the reply until it is on, then sends it.
    /// Leaving System Settings for another app without turning it on, or two minutes going by, copies the reply and opens
    /// the session instead, as before. Esc on the card drops the wait.
    private func waitForAccess(_ text: String, for p: Project) {
        guard waitingReply == nil else { return }
        waitingReply = (p.id, text)
        onboardingAction("accessibility")   // redraws: Send now says it is waiting
        // Asking for a password or showing the system's own prompt is still part of turning it on; so is coming back to the card.
        let passing: Set<String> = ["com.apple.SecurityAgent", "com.apple.coreservices.uiagent", "com.apple.UserNotificationCenter",
                                    "com.apple.LocalAuthentication.UIAgent", Bundle.main.bundleIdentifier ?? "app.perch.mac"]
        waitingTask?.cancel()
        waitingTask = Task { [weak self] in
            let start = Date()
            var sawSettings = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.waitingReply != nil else { return }
                if AXIsProcessTrusted() { self.sendWaitingReply(); return }
                let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
                if front == "com.apple.systempreferences" { sawSettings = true; continue }
                guard (sawSettings && !passing.contains(front)) || Date().timeIntervalSince(start) > 120 else { continue }
                // The switch can take a moment to count after it is turned on.
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, self.waitingReply != nil else { return }
                if AXIsProcessTrusted() { self.sendWaitingReply() } else { self.giveUpWaiting() }
                return
            }
        }
    }
    private func sendWaitingReply() {
        guard let w = waitingReply else { return }
        waitingReply = nil; waitingTask = nil
        if !accessibilityWas { accessibilityWas = true; onAccessibilityGranted?() }
        guard projects.contains(where: { $0.id == w.id }) else { push(); return }
        reply(w.text, to: w.id)
    }
    /// Access never came: the reply is copied and the session opens, for you to paste.
    private func giveUpWaiting() {
        guard let w = waitingReply else { return }
        waitingReply = nil; waitingTask = nil
        askedForAccessibility = true   // already asked
        drafts[w.id] = nil
        guard projects.contains(where: { $0.id == w.id }) else { push(); return }
        pasteReply(w.text, to: w.id)
    }
    private func cancelWaiting() {
        guard waitingReply != nil else { return }
        waitingReply = nil; waitingTask?.cancel(); waitingTask = nil
        push()
    }

    /// Reply by pasting: Pick up brings the session forward, then the words are pasted and sent. Needs Accessibility.
    /// Then you are put back where you were: that app and window, and in Claude the session it showed (`claudeShown`).
    /// `send` false: paste only, leaving it with your draft for you to send (a draft was in the field).
    private func pasteReply(_ text: String, to pid: String? = nil, claudeShown: String? = nil, back: WhereYouWere? = nil, send: Bool = true) {
        guard let i = projectIndex(pid) else { return }
        let back = back ?? whereYouWere(), targetSession = projects[i].desktopSessionId
        let trusted = AXIsProcessTrusted()
        if !trusted, !askedForAccessibility {
            askedForAccessibility = true   // ask once per launch, never in a loop
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        }
        let pb = NSPasteboard.general
        let saved = trusted ? Clipboard.save() : nil
        pb.clearContents(); pb.setString(text, forType: .string)
        let ours = pb.changeCount
        let frontBefore = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let app = Agent.of(projects[i].app).short, terminal = projects[i].terminal
        let cursorTitle = projects[i].app == Agent.cursor.id ? CursorWindow.title(of: projects[i]) : nil, cursorChat = projects[i].app == Agent.cursor.id ? projects[i].sessionId : nil
        pickUp(i) { [weak self] landing in
            guard trusted else { self?.say("Reply copied"); return }
            let target: String, settle: () async -> Bool
            switch landing {
            case .app(let app, exact: true):
                // Already in front means the app navigates inside itself, which takes longer than coming forward.
                target = app; let wait = frontBefore == app ? 1.6 : 0.9
                settle = { try? await Task.sleep(for: .seconds(wait)); return true }
            case .newTerminal(let app, let cwd, let agent):
                // Type only once the agent is running, never into the shell before it.
                target = app
                settle = {
                    for _ in 0..<60 {
                        if await Task.detached(operation: { LiveSessions.all().contains { $0.cwd == cwd && $0.agent == agent } }).value {
                            try? await Task.sleep(for: .seconds(1.5)); return true
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    return false
                }
            default:
                // A terminal tab that was only a guess is not left in front: pasting there could answer another session.
                // The terminal may still be coming forward from its own script, so this waits a moment.
                if terminal { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { back.restore() } }
                NSLog("Perch: reply left on the clipboard (no exact session to type into)"); self?.say("Reply copied"); return
            }
            Task {
                for _ in 0..<50 {
                    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == target { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard await settle(), NSWorkspace.shared.frontmostApplication?.bundleIdentifier == target else {
                    NSLog("Perch: reply left on the clipboard (\(target) did not come forward)"); self?.say("Paste in \(app)"); return
                }
                // Cursor's link may have found no such chat, or Cursor was still starting: its prompt takes the words only once its
                // window shows this very chat, never the new chat it would open on.
                if let want = cursorTitle, let chat = cursorChat {
                    // The words are pasted only once Cursor's own saved selection names this chat (a title can be shared).
                    var shown = false
                    for _ in 0..<60 {
                        if await Task.detached(operation: { CursorWindow.confirmed(chat: chat, title: want) }).value { shown = true; break }
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                    guard shown else { NSLog("Perch: reply left on the clipboard (Cursor does not show the chat)"); self?.say("Paste in \(app)"); return }
                }
                let src = CGEventSource(stateID: .combinedSessionState)
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: down)
                    e?.flags = .maskCommand
                    e?.post(tap: .cghidEventTap)
                }
                // You wrote it and pressed Send, so it is sent: Return after the paste. Not when a draft was there: it would go too,
                // so both stay in the field for you, where you are, and nothing is put back over them.
                guard send else { NSLog("Perch: reply pasted beside a draft in \(target), not sent"); self?.say("Pasted after your draft"); return }
                try? await Task.sleep(for: .milliseconds(250))
                for down in [true, false] { CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: down)?.post(tap: .cghidEventTap) }
                NSLog("Perch: sent reply into \(target)")
                try? await Task.sleep(for: .milliseconds(600))
                if let saved, pb.changeCount == ours { Clipboard.restore(saved) }
                // Back where you were: in Claude, the session it showed; then that app and window.
                if let shown = claudeShown, shown != targetSession, let url = URL(string: "claude://code/continue?session=\(shown)") {
                    NSWorkspace.shared.open(url); try? await Task.sleep(for: .milliseconds(500))
                }
                back.restore()
            }
        }
    }

    /// Files dropped on the card or pasted from Finder: attached to the reply (which opens for them if it can), the new
    /// session's prompt, or Send feedback. Their icons follow a moment later, read off the main thread (a picture is a
    /// thumbnail of it); for feedback, first the size each goes at, so the page can say what will not fit.
    private func addPaths(_ paths: [String]) {
        let feedback = machine.phase == .settings
        // feedback goes by email, which takes files, not folders
        let paths = feedback ? paths.filter { (try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true } : paths
        guard !paths.isEmpty, let data = try? JSONEncoder().encode(paths), let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.perch && window.perch.paths(\(json))", completionHandler: nil)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if feedback {
                var sizes: [String: Int] = [:]
                for p in paths { sizes[p] = FeedbackSender.size(p) }
                if let data = try? JSONEncoder().encode(sizes), let json = String(data: data, encoding: .utf8) {
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.web.evaluateJavaScript("window.perch && window.perch.fileSizes(\(json))", completionHandler: nil) } }
                }
            }
            var icons: [String: String] = [:]
            for p in paths { icons[p] = AppIcons.file(p) }
            guard let data = try? JSONEncoder().encode(icons), let json = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.web.evaluateJavaScript("window.perch && window.perch.fileIcons(\(json))", completionHandler: nil) } }
        }
    }

    /// Send feedback is open: its fields have the keyboard (the page says when it opens and closes), and Perch is the app
    /// in front, as for a reply, so the Mac's file picker can come forward and a launcher's paste lands in the field.
    private var feedbackOpen = false
    private func setFeedbackOpen(_ on: Bool) {
        guard on != feedbackOpen else { return }
        feedbackOpen = on
        if !replyOpen { frontForReply(on) }
        if on { panel.makeKey() }
    }
    /// Attach on Send feedback: the Mac's own picker, any number of files.
    private func chooseFiles() {
        pickingUntil = .distantFuture
        let p = NSOpenPanel()
        p.canChooseDirectories = false; p.canChooseFiles = true; p.allowsMultipleSelection = true; p.prompt = "Attach"
        p.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop")
        NSApp.activate(ignoringOtherApps: true)
        // macOS may not let Perch become the app in front from a key in its panel: the picker comes up over whatever is in
        // front anyway, with the keyboard, rather than open behind it unseen
        defer { p.orderFrontRegardless(); p.makeKey() }
        p.begin { [weak self] r in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pickingUntil = Date().addingTimeInterval(1.5)
                NSApp.activate(ignoringOtherApps: true); self.panel.makeKey()
                guard r == .OK, self.machine.phase == .settings else { return }
                self.addPaths(p.urls.map(\.path))
            }
        }
    }

    /// A word beside the notch once the card has closed, when something did not go as you would expect.
    private func say(_ text: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            let arg = (try? String(data: JSONEncoder().encode(text), encoding: .utf8)) ?? "\"\""
            self?.web.evaluateJavaScript("window.perch && window.perch.say(\(arg ?? "\"\""))", completionHandler: nil)
        }
    }

    // MARK: settings
    var onIdleMinutesChanged: ((Int) -> Void)?

    /// What Settings and onboarding offer: every agent Perch supports, on this Mac or not, then the places agents run in (a
    /// place has no sessions of its own: switched off, the sessions running in it get no row). A place's count stays 0 so a
    /// session is not counted twice.
    private func sourcesState() -> [UISnapshot.Source] {
        let counts = (provider as? RealSessionProvider)?.counts ?? [:]
        let on = Prefs.enabledSources, placesOff = Prefs.placesOff
        let names = ["conductor": "Conductor", "vscode": "VS Code", "herdr": HerdrApp.url != nil ? "Herdr" : "herdr", "tmux": "tmux", "cmux": "cmux", "agterm": "agterm"]
        return Agent.all.map { a in
            // Chats go by count alone: their titles can be personal, and onboarding shows them before you choose.
            UISnapshot.Source(id: a.id, name: a.name, count: counts[a.id]?.count ?? 0, names: a.id == Agent.chat.id ? [] : counts[a.id]?.names ?? [], enabled: on.contains(a.id))
        } + Prefs.placeIds.map { UISnapshot.Source(id: $0, name: names[$0] ?? $0, count: 0, names: [], enabled: !placesOff.contains($0)) }
    }

    /// The places Perch follows a session into that are on this Mac: their apps, or their commands where they have none.
    private func placesState() -> [UISnapshot.Place] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let bins = ["/opt/homebrew/bin/", "/usr/local/bin/", home + "/.local/bin/", home + "/.cargo/bin/"]
        let command = { (c: String) in bins.contains { FileManager.default.isExecutableFile(atPath: $0 + c) } }
        return [("conductor", "Conductor", AppIcons.url("conductor") != nil), ("vscode", "VS Code", AppIcons.url("vscode") != nil), ("herdr", HerdrApp.url != nil ? "Herdr" : "herdr", command("herdr") || HerdrApp.url != nil),
                ("tmux", "tmux", command("tmux")), ("cmux", "cmux", AppIcons.url("cmux") != nil),
                ("agterm", "agterm", AppIcons.url("agterm") != nil)]
            .filter(\.2).map { UISnapshot.Place(id: $0.0, name: $0.1) }
    }

    private func settingsState() -> UISnapshot.Settings {
        return UISnapshot.Settings(sources: sourcesState(), places: placesState(), accessibility: AXIsProcessTrusted(),
                                   idleMinutes: Prefs.idleMinutes, questionSeconds: Prefs.questionSeconds, login: SMAppService.mainApp.status == .enabled, live: liveState,
                                   hasExternal: NSScreen.screens.contains { $0.notchSize == nil }, hoverExternal: Prefs.hoverExternal,
                                   showOn: Prefs.showOn.raw, displays: displaysState(), shortcut: shortcutState("open"),
                                   newShortcut: .init(keys: Prefs.newShortcut.keys, custom: Prefs.newShortcut != Prefs.standardNew),
                                   accessWas: access.had, back: machine.settingsFrom != nil, showPRs: Prefs.prShow, prs: prsSetting, charAtNotch: Prefs.charAtNotch)
    }
    /// Checks, as the page shows it: on, off, or why it cannot be (no GitHub CLI, or no login).
    private var prsSetting: String {
        switch PullRequestState.shared.availability {
        case .notInstalled?: return "nogh"
        case .notSignedIn?: return "login"
        case .ready?: return Prefs.prChecks ? "on" : "off"
        case nil: return "off"
        }
    }
    /// The connected displays, then a chosen one that is not connected, under the name it had when chosen.
    private func displaysState() -> [UISnapshot.Display] {
        var all = NSScreen.screens.map { UISnapshot.Display(id: $0.displayID, name: $0.localizedName, connected: true) }
        if case .display(let id) = Prefs.showOn, !all.contains(where: { $0.id == id }) {
            all.append(UISnapshot.Display(id: id, name: Prefs.showOnName ?? "Display", connected: false))
        }
        return all
    }

    /// "on" when every enabled agent on this Mac has Perch's hook installed.
    private var liveState: String {
        let on = Prefs.enabledSources.filter { id in HookInstaller.agents.contains(id) && (["claude", "codex"].contains(id) || AgentPresence.installed(.of(id))) }
        return !on.isEmpty && on.allSatisfy(HookInstaller.isInstalled) ? "on" : "off"
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { NSLog("Perch: launch at login failed: \(error)") }
    }

    // MARK: Accessibility it had, gone
    /// macOS ties Accessibility to the code signature: an update signed another way drops it without a word, and the
    /// Command+Option tap and replies to Claude stop. Perch reads it every two seconds, remembers that it had it, and says once
    /// per loss that it is gone (AccessLoss): on the update's own What's new card, or in a notch row at a quiet moment.
    private var access = AccessLoss.seeded(had: Prefs.accessHad, hadOn: Prefs.accessHadOn, said: Prefs.accessSaid, onboarded: Prefs.onboarded)
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return e }()
    private static let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    private let launchedAt = Date()
    /// What's new showed the loss, so it says Accessibility is on once it is, and closing it counts as said.
    private var wnCarriedAccess = false
    private var accessTimer: Timer?
    /// What's new asks for Accessibility: a press outside (in System Settings, to turn the switch on) or another app coming
    /// forward does not close it until it says Accessibility is on.
    private var wnHoldsForAccess: Bool { machine.phase == .whatsNew && access.holdsCard(carried: wnCarriedAccess) }
    private func startWatchingAccess() {
        checkAccess()
        accessTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkAccess() } }
    }
    private func checkAccess() {
        let before = accessSig()
        let trusted = AXIsProcessTrusted()
        if access.observe(trusted: trusted, build: Self.build, now: Date()) {
            // back on: the tap starts again (it is set up only while Accessibility is on)
            accessibilityWas = true; onAccessibilityGranted?()
        } else if !trusted { accessibilityWas = false }   // lost: when it comes back, the tap is started again
        saveAccess()
        if accessSig() != before { push() }
    }
    private func saveAccess() {
        if Prefs.accessHad != access.had { Prefs.accessHad = access.had }
        if Prefs.accessHadOn != access.hadOn { Prefs.accessHadOn = access.hadOn }
        if Prefs.accessSaid != access.said { Prefs.accessSaid = access.said }
    }
    /// What the notch row says. Not in the first seconds after launch, while an update's own word comes first (Updated or
    /// What's new), nor while What's new waits or shows: the card carries it after an update, and the row follows it otherwise.
    private func accessRow() -> UISnapshot.AccessRow? {
        guard Date().timeIntervalSince(launchedAt) > 6, whatsNew == nil, let phase = access.row(now: Date()) else { return nil }
        return .init(phase: phase.rawValue, afterUpdate: access.afterUpdate(build: Self.build), since: access.losses)
    }
    private func accessSig() -> String {
        "\(accessRow().map { "\($0.phase)\($0.since)" } ?? "-")|\(access.card(carried: wnCarriedAccess)?.rawValue ?? "-")|\(access.lost)"
    }

    // MARK: onboarding
    var onAccessibilityGranted: (() -> Void)?
    /// The hello beside the notch that follows setup. For trying it out (`--hello`).
    func sayHello() { web.evaluateJavaScript("window.perch && window.perch.hi()", completionHandler: nil) }
    /// The page drew your character for the menu bar.
    var onMenuIcon: ((NSImage) -> Void)?
    private var onbStep = 0
    /// Hello, then six setup steps: look, Accessibility, your shortcut, apps, live status, all set.
    /// With the GitHub CLI signed in, a seventh step offers to check pull requests: eight in all.
    private var onbTotal: Int { onbPR ? 8 : 7 }
    private var onbPR = false
    private var accessibilityWas = AXIsProcessTrusted()
    private var onbTask: Task<Void, Never>?
    /// Just the character step (Settings or the menu bar), not the whole setup.
    private var onbOnly = false
    /// Done and Esc return to Settings, where it was opened from.
    private var onbBackToSettings = false

    func startOnboarding(step: Int = 0, characterOnly: Bool = false) {
        guard machine.phase == .idle else { return }
        onbStep = step; onbOnly = characterOnly; onbBackToSettings = false
        onbPR = PullRequestState.shared.availability == .ready
        snoozeTask?.cancel(); openedByHover = false; proactiveOpen = false
        place(on: ScreenChooser.target())
        if step >= 4 { refreshProjects() }
        send(.openOnboarding)
    }

    private func onboardingState() -> UISnapshot.Onboarding {
        // Scanning until the first scan is in, never again: every scan covers every agent, and the session files change
        // (and start a scan) every half second while an agent works.
        return UISnapshot.Onboarding(step: onbStep, total: onbTotal, accessibility: AXIsProcessTrusted(), scanning: !scannedOnce, sources: sourcesState(), places: placesState(), only: onbOnly, live: liveState, shortcut: shortcutState(), prs: Prefs.prChecks && PullRequestState.shared.availability == .ready ? "on" : "off")
    }

    /// Leaves the character page: back to Settings when it came from there, otherwise closed.
    private func finishCharacter() {
        if onbBackToSettings { send(.openSettings) } else { send(.dismiss) }
    }

    private func onboardingAction(_ action: String) {
        switch action {
        case "next":
            if onbOnly {
                // Done with a shortcut chosen saves it: the keys spring and the card glows green, then back to where it came from.
                if let chosen = recorder?.pending {
                    finishRecording(.record(chosen))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                        guard let self, self.machine.phase == .onboarding, self.onbOnly, self.shortcutSaved else { return }
                        self.finishCharacter()
                    }
                    return
                }
                finishCharacter(); return
            }
            onbStep = min(onbStep + 1, onbTotal - 1)
            if onbStep == 4 { refreshProjects() }   // the apps step shows what the scan found
            stopRecording(); shortcutTried = false; shortcutSaved = false
        case "back": onbStep = max(onbStep - 1, 0); stopRecording(); shortcutTried = false; shortcutSaved = false
        case "finish": send(.dismiss); return
        case "accessibility":
            // A switch that is on but not working belongs to an older build of Perch (another signature). Clear Perch's own
            // entry, only when it is not working anyway, so asking adds a fresh one for this build.
            if !AXIsProcessTrusted() {
                let reset = Process(); reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                reset.arguments = ["reset", "Accessibility", Bundle.main.bundleIdentifier ?? "app.perch.mac"]
                try? reset.run(); reset.waitUntilExit()
            }
            // Ask macOS, and let its own prompt take them to System Settings. macOS lists Perch in the Accessibility pane only once
            // that prompt is answered with Open System Settings; opening the pane ourselves covered the prompt and showed a
            // list without Perch in it. A prompt put away with Deny comes back the next time, since the entry is reset above.
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        case "restart": relaunch(); return
        default: break
        }
        push()
    }

    /// Starts a fresh copy of Perch and quits this one. Some permissions only apply to a new process.
    private func relaunch() {
        Prefs.resumeStep = onbStep
        let task = Process(); task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.8; open -n \"\(Bundle.main.bundlePath)\""]
        try? task.run()
        NSApp.terminate(nil)
    }

    /// While onboarding is up, notice permission changes within a second so the card reacts as you click in System Settings.
    private func watchOnboarding() {
        onbTask?.cancel()
        onbTask = Task { [weak self] in
            var last = ""
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, self.machine.phase == .onboarding || self.machine.phase == .settings else { return }
                let trusted = AXIsProcessTrusted()
                if trusted, !self.accessibilityWas { self.accessibilityWas = true; self.onAccessibilityGranted?() }
                let key = "\(trusted)|\(self.scannedOnce)|\(self.projects.count)|\(Prefs.enabledSources.sorted())|\(self.liveState)"
                if key != last { last = key; self.push() }
            }
        }
    }

    // MARK: the shortcut that opens Perch
    /// Called with true while a new shortcut is being recorded (the old one is paused) and false after (it is applied again).
    var onShortcutRecording: ((Bool) -> Void)?
    /// Whether a combo shortcut is really registered (another app may hold it).
    var openComboWorks: (() -> Bool)?
    private var recorder: ShortcutRecorder?
    private var shortcutError = ""
    /// Setup's shortcut step: you tapped it, and it turned green.
    private var shortcutTried = false
    /// You just recorded it: the page says so and springs the keys, so a new shortcut never lands without a word.
    private var shortcutSaved = false
    private var shortcutAttempt: [String] = []
    private var shortcutPending: [String] = []
    private var shortcutPicks = 0
    private var shortcutRefusals = 0

    /// The recorder's shortcut, or `which` one: Settings' Open Perch row always shows Open Perch's, so a New session
    /// shortcut just recorded neither shows its keys there nor springs it.
    private func shortcutState(_ which: String? = nil) -> UISnapshot.ShortcutState {
        let w = which ?? recordingFor, mine = w == recordingFor
        let new = w == "new", s = new ? Prefs.newShortcut : Prefs.openShortcut
        var works = true, why = ""
        if s.kind == .tap, !AXIsProcessTrusted() { works = false; why = "A tap needs Accessibility. Allow it, or record a key combo." }
        else if s.kind == .combo, (new ? newComboWorks?() : openComboWorks?()) == false { works = false; why = "Another app already uses this shortcut. Record a different one." }
        return UISnapshot.ShortcutState(keys: s.keys, kind: s.kind.rawValue, custom: new ? s != Prefs.standardNew : !s.isStandard, recording: mine && recorder != nil, error: mine ? shortcutError : "", tried: mine && shortcutTried, saved: mine && shortcutSaved, works: works, why: why,
                                       attempt: mine ? shortcutAttempt : [], refusals: mine ? shortcutRefusals : 0, pending: mine ? shortcutPending : [], picks: mine ? shortcutPicks : 0, which: w)
    }
    /// Which shortcut the recorder page records: "open" or "new" (New session's, from its row in Settings).
    private var recordingFor = "open"
    var onNewShortcutChanged: (() -> Void)?
    var newComboWorks: (() -> Bool)?

    private func shortcutAction(_ action: String) {
        if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil { NSLog("Perch shortcut action: \(action)") }
        switch action {
        case "record":
            guard recorder == nil else { return }
            recorder = ShortcutRecorder(); shortcutError = ""; shortcutAttempt = []; shortcutPending = []; shortcutTried = false; shortcutSaved = false
            onShortcutRecording?(true)
        case "cancel": stopRecording()
        case "reset":
            if recordingFor == "new" { Prefs.newShortcut = Prefs.standardNew } else { Prefs.openShortcut = .standard }
            shortcutTried = false; shortcutSaved = true; recorder = nil; shortcutError = ""; onShortcutRecording?(false)
            if recordingFor == "new" { onNewShortcutChanged?() }
        default: break
        }
        push()
    }

    private func stopRecording() {
        guard recorder != nil else { return }
        recorder = nil; shortcutError = ""; shortcutAttempt = []; shortcutPending = []
        onShortcutRecording?(false)
    }

    private func recordKey(_ e: NSEvent) {
        guard !e.isARepeat else { return }
        finishRecording(recorder?.keyDown(keyCode: Int(e.keyCode), typed: e.charactersIgnoringModifiers, mods: ShortcutMods(e.modifierFlags)) ?? .none)
    }

    /// The modifier keys held right now, for the shortcut step's big keys and the recorder to show as you press them.
    private func pushHeld(_ e: NSEvent) {
        guard machine.phase == .onboarding || machine.phase == .settings else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: ShortcutMods(e.modifierFlags).glyphs), let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.perch && window.perch.held(\(json))", completionHandler: nil)
    }

    private func recordFlags(_ e: NSEvent) {
        guard recorder != nil else { return }
        finishRecording(recorder?.flagsChanged(mods: ShortcutMods(e.modifierFlags)) ?? .none)
    }

    private func finishRecording(_ outcome: ShortcutRecorder.Outcome) {
        if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil, outcome != .none { NSLog("Perch shortcut: \(outcome)") }
        switch outcome {
        case .none: return
        case .cancel:
            // On the page Settings opened, Esc is the way back.
            stopRecording()
            if machine.phase == .onboarding, onbOnly { finishCharacter(); return }
        case .refused(let why, let keys): shortcutError = why; shortcutAttempt = keys; shortcutRefusals += 1
        case .chosen(let s): shortcutPending = s.keys; shortcutPicks += 1; shortcutError = ""; shortcutAttempt = []
        case .record(let s) where recordingFor == "new" && (s.kind == .tap || s == Prefs.openShortcut):
            // New session's shortcut is a key combo, and not the one that opens Perch.
            shortcutError = s.kind == .tap ? "New session needs a key too, like \u{2325}\u{2318}N." : "That one opens Perch. Press a different one."
            shortcutAttempt = s.keys; shortcutPending = []; shortcutRefusals += 1
        case .record(let s):
            if recordingFor == "new" { Prefs.newShortcut = s } else { Prefs.openShortcut = s }
            shortcutTried = false; shortcutSaved = true; recorder = nil; shortcutError = ""; shortcutAttempt = []; shortcutPending = []; onShortcutRecording?(false)
            if recordingFor == "new" { onNewShortcutChanged?() }
        }
        push()
    }

    // MARK: keys
    private func startKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
            guard let self, self.machine.phase != .idle else { return e }
            if e.type == .flagsChanged { self.recordFlags(e); self.pushHeld(e); return e }
            if self.recorder != nil { self.recordKey(e); return nil }
            if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil { NSLog("Perch key: \(e.keyCode) in \(self.machine.phase)") }
            // What's new, once the pointer is on it: the arrows and Page Up and Down scroll its list; Return or Esc is Got it.
            if self.machine.phase == .whatsNew {
                let scroll: [UInt16: String] = [125: "down", 126: "up", 121: "pageDown", 116: "pageUp"]
                if let k = scroll[e.keyCode] { self.web.evaluateJavaScript("window.perch && window.perch.wnScroll('\(k)')", completionHandler: nil); return nil }
                if [36, 76, 53].contains(e.keyCode) { self.whatsNewDone(); return nil }
                return e
            }
            if self.machine.phase == .onboarding {
                let letter = KeyLayout.shortcut(typed: e.charactersIgnoringModifiers, keyCode: e.keyCode)
                if letter == "s" { self.web.evaluateJavaScript("window.perch && window.perch.onbKey('skip')", completionHandler: nil); return nil }
                if letter == "c", e.modifierFlags.intersection([.command, .control, .option]).isEmpty { self.web.evaluateJavaScript("window.perch && window.perch.onbKey('change')", completionHandler: nil); return nil }
                switch e.keyCode {
                case 36, 76: self.web.evaluateJavaScript("window.perch && window.perch.onbKey('enter')", completionHandler: nil)
                case 123: self.web.evaluateJavaScript("window.perch && window.perch.onbKey('left')", completionHandler: nil)
                case 124: self.web.evaluateJavaScript("window.perch && window.perch.onbKey('right')", completionHandler: nil)
                case 125: self.web.evaluateJavaScript("window.perch && window.perch.onbKey('down')", completionHandler: nil)
                case 126: self.web.evaluateJavaScript("window.perch && window.perch.onbKey('up')", completionHandler: nil)
                case 53: if self.onbOnly { self.finishCharacter() } else { self.send(.dismiss) }
                default: return e
                }
                return nil
            }
            if self.machine.phase == .settings {
                // The shortcut that opened Settings closes it, as Esc does.
                if e.modifierFlags.contains(.command), KeyLayout.shortcut(typed: e.charactersIgnoringModifiers, keyCode: e.keyCode) == "," { self.send(.back); return nil }
                // Send feedback: its fields take the keys (the page goes back on Esc). Perch has no Edit menu, so Command+V and
                // friends are sent to the field here; a file copied in Finder or a picture on the clipboard is attached.
                if self.feedbackOpen {
                    let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
                    if flags == .command, KeyLayout.shortcut(typed: e.charactersIgnoringModifiers, keyCode: e.keyCode) == "o" { self.chooseFiles(); return nil }   // Attach
                    let edits: [String: String] = ["v": "paste:", "c": "copy:", "x": "cut:", "a": "selectAll:", "z": flags.contains(.shift) ? "redo:" : "undo:"]
                    if flags.subtracting(.shift) == .command, let action = edits[KeyLayout.shortcut(typed: e.charactersIgnoringModifiers, keyCode: e.keyCode)] {
                        if action == "paste:", let paths = Clipboard.pastedFiles() { self.addPaths(paths); return nil }
                        NSApp.sendAction(Selector((action)), to: nil, from: self); return nil
                    }
                    return e
                }
                // Settings works from the keyboard: arrows choose a row, Return or Space changes it, Esc is Done (or closes the
                // Apps menu first; the page decides and says "back").
                let keys: [UInt16: String] = [36: "enter", 76: "enter", 49: "enter", 123: "left", 124: "right", 125: "down", 126: "up"]
                if let k = keys[e.keyCode] { self.web.evaluateJavaScript("window.perch && window.perch.setKey('\(k)')", completionHandler: nil); return nil }
                if e.keyCode == 53 { self.web.evaluateJavaScript("window.perch && window.perch.setKey('esc')", completionHandler: nil); return nil }
                return e
            }
            if self.machine.phase == .newSession {
                let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
                let edits: [String: String] = ["v": "paste:", "c": "copy:", "x": "cut:", "a": "selectAll:", "z": flags.contains(.shift) ? "redo:" : "undo:"]
                if flags.subtracting(.shift) == .command, let action = edits[KeyLayout.shortcut(typed: e.charactersIgnoringModifiers, keyCode: e.keyCode)] {
                    // A file copied in Finder, or a picture on the clipboard (a screenshot), is attached, into the prompt (on to it from an earlier step), as on a reply.
                    if action == "paste:", let paths = Clipboard.pastedFiles() {
                        self.addPaths(paths); return nil
                    }
                    NSApp.sendAction(Selector((action)), to: nil, from: self); return nil
                }
                return e
            }
            // The More popup: Up, Down, Return, Esc and the letter of each row go to the page, which knows its rows. Renaming is a field,
            // so the keys go to it (the page takes Return and Esc there).
            if !self.manageMode.isEmpty, self.manageMode != "rename" {
                let ch = KeyLayout.shortcut(typed: e.charactersIgnoringModifiers, keyCode: e.keyCode)
                let name: String? = switch e.keyCode { case 53: "Escape"; case 36, 76: "Enter"; case 125: "ArrowDown"; case 126: "ArrowUp"
                    default: ch.count == 1 && ch.first!.isLetter && e.modifierFlags.intersection([.command, .control, .option]).isEmpty ? ch : nil }
                if e.modifierFlags.contains(.command), ch == "k" { self.web.evaluateJavaScript("window.perch && window.perch.manageToggle()", completionHandler: nil); return nil }
                if let name { self.web.evaluateJavaScript("window.perch && window.perch.manageKeyName('\(name)')", completionHandler: nil) }
                return nil
            }
            if self.replyOpen || self.manageMode == "rename" {
                if e.keyCode == 53, self.replyOpen { self.web.evaluateJavaScript("window.perch && window.perch.replyMenu(false)", completionHandler: nil); return nil }
                // Perch has no Edit menu, so nothing turns Command+V and friends into actions: send them to the field ourselves.
                let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
                let edits: [String: String] = ["v": "paste:", "c": "copy:", "x": "cut:", "a": "selectAll:", "z": flags.contains(.shift) ? "redo:" : "undo:"]
                if flags.subtracting(.shift) == .command, let action = edits[KeyLayout.shortcut(typed: e.charactersIgnoringModifiers, keyCode: e.keyCode)] {
                    // A file copied in Finder is attached by its path; a picture on the clipboard (a screenshot) is saved and attached the same way.
                    if action == "paste:", self.replyOpen, let paths = Clipboard.pastedFiles() {
                        self.addPaths(paths); return nil
                    }
                    NSApp.sendAction(Selector((action)), to: nil, from: self); return nil
                }
                return e
            }
            // Preview: Space closes it again, as Quick Look does; the arrows and Page Up and Down scroll, Command+C copies it, R turns it into a reply, Esc or Left goes back.
            if self.previewOpen {
                let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
                let letter = KeyLayout.shortcut(typed: e.charactersIgnoringModifiers, keyCode: e.keyCode)
                let key: String?
                switch e.keyCode {
                case 53, 123, 49: key = "close"
                case 121: key = "pageDown"
                case 116: key = "pageUp"
                case 125: key = flags.contains(.command) ? "end" : "down"
                case 126: key = flags.contains(.command) ? "top" : "up"
                case 36, 76: key = nil
                default: key = flags == .command && letter == "c" ? "copy" : flags.isEmpty && letter == "r" ? "reply" : nil
                }
                if let key { self.web.evaluateJavaScript("window.perch && window.perch.previewKey('\(key)')", completionHandler: nil); return nil }
                if e.keyCode != 36, e.keyCode != 76 { return nil }
            }
            // Words selected on the card: Command+C copies them. Perch has no Edit menu to do it.
            if self.textSelected, e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
               KeyLayout.shortcut(typed: e.charactersIgnoringModifiers, keyCode: e.keyCode) == "c" {
                NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self); return nil
            }
            // Letters by what they type, so N, R and the comma work on any Latin layout; on Hebrew and other layouts, by their place on a US keyboard.
            // Digits also by position (AZERTY).
            let ch = KeyLayout.shortcut(typed: e.charactersIgnoringModifiers, keyCode: e.keyCode)
            if self.snoozeMenuOpen {
                if ch == "1" || e.keyCode == 18 { self.snooze("30m") }
                else if ch == "2" || e.keyCode == 19 { self.snooze("2h") }
                else if ch == "3" || e.keyCode == 20 { self.snooze("tomorrow") }
                else if [53, 48, 36, 76].contains(e.keyCode) || ch == "n" { self.web.evaluateJavaScript("window.perch && window.perch.snoozeMenu(false)", completionHandler: nil) }
                else { return e }
                return nil
            }
            let list = self.machine.phase == .open || self.machine.phase == .switcher
            // A question on the card: the page keeps which one you are on, so its keys go there.
            if self.machine.phase == .open, self.projects.indices.contains(self.machine.selected),
               let ask = self.projects[self.machine.selected].ask, ask.kind == .question, ask.answerable {
                let keys: [UInt16: String] = [36: "enter", 76: "enter", 51: "back", 123: "left", 124: "next"]
                let k = keys[e.keyCode] ?? (ch.count == 1 && "123456789".contains(ch) ? ch : nil)
                if let k { self.web.evaluateJavaScript("window.perch && window.perch.askKey('\(k)')", completionHandler: nil); self.restartTimer(); return nil }
            }
            if self.machine.phase == .switcher {
                // Typing narrows the list, in a field with a caret: Left and Right move through it, Command+A selects it all, Command+C copies.
                // Backspace edits, Esc clears what you typed before it closes anything.
                let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
                let wordsOrEdges: FilterField.Step = mods.contains(.command) ? .edge : mods.contains(.option) ? .word : .char
                let marked = { self.listMarked = true; self.web.evaluateJavaScript("window.perch && window.perch.listKey()", completionHandler: nil) }
                if e.keyCode == 51 { if !self.listField.isEmpty { self.listField.deleteBackward(word: mods.contains(.option)); self.filterChanged() }; return nil }
                if e.keyCode == 117 { if !self.listField.isEmpty { self.listField.deleteForward(); self.filterChanged() }; return nil }
                if e.keyCode == 53, !self.listField.isEmpty { self.listQuery = ""; self.filterChanged(); return nil }
                if !self.listField.isEmpty, [[], .command, .option].contains(mods.subtracting(.shift)) {
                    // Right at the end of the text still opens the row you are on (below).
                    if e.keyCode == 123 || (e.keyCode == 124 && (!self.listField.atEnd || mods.contains(.shift))) {
                        self.listField.move(e.keyCode == 123 ? -1 : 1, by: wordsOrEdges, extend: mods.contains(.shift)); marked(); self.push(); return nil
                    }
                }
                if mods == .command, !self.listField.isEmpty {
                    switch KeyLayout.shortcut(typed: e.charactersIgnoringModifiers, keyCode: e.keyCode) {
                    case "a": self.listField.selectAll(); marked(); self.push(); return nil
                    case "c": if self.listField.hasSelection { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(self.listField.selected, forType: .string) }; return nil
                    default: break
                    }
                }
                // Space with nothing typed previews the row you are on, as Finder does; once you type, it is a space in the filter.
                if e.keyCode == 49, self.listField.isEmpty, self.listMarked, !self.pendingPicked, !ListFilter.shown(self.projects, self.listQuery).isEmpty,
                   self.projects.indices.contains(self.machine.selected), self.projects[self.machine.selected].ask == nil, !(self.projects[self.machine.selected].said ?? "").isEmpty {
                    self.send(.back)
                    self.web.evaluateJavaScript("window.perch && window.perch.previewMenu(true, 'list')", completionHandler: nil); return nil
                }
                if e.keyCode == 125 || e.keyCode == 126 { marked(); self.stepList(e.keyCode == 125 ? 1 : -1); return nil }
                let typed = e.characters ?? ""
                if e.modifierFlags.intersection([.command, .control]).isEmpty, typed.count == 1,
                   typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }) {
                    if !(typed == " " && self.listField.isEmpty) { self.listField.insert(typed); marked(); self.filterChanged() }
                    return nil
                }
                // Nothing left to open or look at when nothing matches.
                if [36, 76, 48, 124].contains(e.keyCode), !self.listMarked || ListFilter.shown(self.projects, self.listQuery).isEmpty { return nil }
            }
            // On the row of a session being started: Return brings its app forward, and it has no details.
            if self.machine.phase == .switcher, self.pendingPicked, self.pendingSlot.shown, [36, 76, 48, 124].contains(e.keyCode) {
                if e.keyCode == 36 || e.keyCode == 76 { self.showStarting() }
                return nil
            }
            if self.machine.phase == .switcher, e.keyCode == 124 { self.send(.back); return nil }   // the details of the row you are on
            switch (e.keyCode, ch) {
            case (36, _), (76, _): self.send(.confirm)
            case (53, _): self.send(.dismiss)
            case (48, _): self.send(self.machine.phase == .open ? .openSwitcher : .back)
            case (123, _): if self.machine.phase == .open { self.send(.openSwitcher) } else { return e }   // back to the list, as Right came from it
            case (125, _): self.send(.next)
            case (126, _): self.send(.previous)
            case (_, ","): if list, e.modifierFlags.contains(.command) { self.send(.openSettings) } else { return e }   // Command+comma, on the card and in the list (where letters filter)
            case (_, "r"):
                // A card with a request on it offers no Reply: a message sent while a question is open dismisses the question.
                let asking = self.projects.indices.contains(self.machine.selected) && self.projects[self.machine.selected].ask != nil
                if self.machine.phase == .open, !asking { self.web.evaluateJavaScript("window.perch && window.perch.replyMenu(true)", completionHandler: nil) } else { return e }
            case (_, "k"):
                // More, on the card and in the list (where letters filter): Command+K, as Raycast opens its actions.
                guard list, !self.manageBusy, e.modifierFlags.contains(.command), self.projects.indices.contains(self.machine.selected),
                      !SessionManage.actions(for: self.projects[self.machine.selected]).isEmpty else { return e }
                self.web.evaluateJavaScript("window.perch && window.perch.manageToggle()", completionHandler: nil)
            case (_, "n"): if self.machine.phase == .open { self.web.evaluateJavaScript("window.perch && window.perch.snoozeMenu(true)", completionHandler: nil) } else { return e }
            case (49, _):
                // Space reads the agent's whole message, as Quick Look does in Finder. Not over a request: that card is for answering.
                let p = self.projects.indices.contains(self.machine.selected) ? self.projects[self.machine.selected] : nil
                if self.machine.phase == .open, let p, p.ask == nil, !(p.said ?? "").isEmpty { self.web.evaluateJavaScript("window.perch && window.perch.previewMenu(true)", completionHandler: nil) } else { return e }
            case (_, "a"), (_, "d"):
                // A permission on the card: A allows, D denies.
                guard self.machine.phase == .open, self.projects.indices.contains(self.machine.selected),
                      let ask = self.projects[self.machine.selected].ask, ask.answerable, ask.kind == .permission else { return e }
                // the page hears it first, so the card closes into the line that says it went
                self.web.evaluateJavaScript("window.perch && window.perch.answering('\(ch == "a" ? "allow" : "deny")')", completionHandler: nil)
                self.answer(ch == "a" ? "allow" : "deny"); return nil
            default: return e
            }
            if self.machine.phase == .open { self.restartTimer(); self.push() }
            return nil
        }
    }
    /// The first row that matches is the one Return opens.
    private func filterChanged() {
        if let first = ListFilter.ordered(projects, listQuery, now: Date()).first { machine.send(.projectsChanged(count: projects.count, selected: first)) }
        push()
    }
    /// Up and down move through the rows that match, wrapping around.
    private func stepList(_ d: Int) {
        // nil stands for the row of a session being started, where the list draws it
        var order: [Int?] = ListFilter.ordered(projects, listQuery, now: Date())
        let slot = pendingSlot
        if slot.shown { order.insert(nil, at: slot.before.flatMap { b in order.firstIndex { $0 == b } } ?? order.count) }
        guard !order.isEmpty else { return }
        let here = pendingPicked && slot.shown ? order.firstIndex { $0 == nil } : order.firstIndex { $0 == machine.selected }
        let next = here.map { order[($0 + d + order.count) % order.count] } ?? order[0]
        pendingPicked = next == nil
        if let next { machine.send(.projectsChanged(count: projects.count, selected: next)) }
        push()
    }
    private func stopKeys() { if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil } }

    /// Only a card you asked for takes the keyboard. Hover and Perch speaking up never do: you may be typing elsewhere,
    /// and Return would pick up a session. A click on the card gives it the keyboard. One exception: a card you hovered
    /// open on something to answer. Its number keys, A, D and Esc must reach Perch, not the agent's own prompt in the
    /// app behind, where Esc dismisses the question.
    private var cardTakesKeys: Bool {
        guard !proactiveOpen else { return false }
        guard openedByHover else { return true }
        return machine.phase == .open && projects.indices.contains(machine.selected) && projects[machine.selected].ask?.answerable == true
    }

    // MARK: mouse. Hover pauses the timer; the panel only catches clicks over the visible card.
    private var cursorTimer: Timer?
    private var lastCursor = CGPoint(x: -1, y: -1)

    /// Checks the cursor 30 times a second while it is near the top of a screen or a card is up, and 4 times a second
    /// otherwise. Reliable where mouse-moved events are not, it feeds the character's eyes, and it lets the Mac idle.
    private var cursorFast = true
    private func startCursorPolling() {
        cursorTimer?.invalidate()
        let t = Timer(timeInterval: cursorFast ? 1.0 / 30.0 : 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let at = NSEvent.mouseLocation
                let top = ScreenChooser.under(at).map { $0.frame.maxY - at.y } ?? 0
                let fast = self.machine.phase != .idle || top < 160
                if fast != self.cursorFast { self.cursorFast = fast; self.startCursorPolling(); return }
                self.mouseMoved()
                self.watchLaunchers()
                if self.handCursor, !self.panel.isKeyWindow, self.machine.phase != .idle || self.activityTakesPointer { NSCursor.pointingHand.set() }
                // The I-beam even with the keyboard: a field opened by key (R, the new session's prompt) gets no moves from WebKit either.
                else if self.textCursor, self.machine.phase != .idle { NSCursor.iBeam.set() }
                let p = NSEvent.mouseLocation
                // The eyes follow it, and a card or activity WebKit is not telling about the pointer lights what is under it.
                if self.machine.phase != .idle || self.activityTakesPointer, self.ready, p != self.lastCursor {
                    self.lastCursor = p
                    let f = self.panel.frame
                    self.web.evaluateJavaScript("window.perch && window.perch.cursor(\(p.x - f.minX), \(f.maxY - p.y))", completionHandler: nil)
                }
            }
        }
        t.tolerance = 0
        RunLoop.main.add(t, forMode: .common)
        cursorTimer = t
    }

    /// macOS ignores a cursor set by an app that is not in front unless the app says it sets the cursor from the background,
    /// and Perch never comes to the front. A private CoreGraphics switch, looked up at run time: without it, no hand.
    private static func setsCursorInBackground() {
        guard let all = dlopen(nil, RTLD_NOW), let conn = dlsym(all, "_CGSDefaultConnection"), let set = dlsym(all, "CGSSetConnectionProperty") else { return }
        typealias Connection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let me = unsafeBitCast(conn, to: Connection.self)()
        _ = unsafeBitCast(set, to: SetProperty.self)(me, me, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }

    /// A click anywhere outside the card closes it, as the button comes up. A press that turns into a drag is decided by
    /// where it ends: on the card (a file from Finder for the reply) the card stays, anywhere else it closes. Not during
    /// onboarding: you click into System Settings in the middle of it.
    private var pressedOutside = false
    /// The drag pasteboard's count when the button went down: it moves on when a drag starts.
    private var dragBase = 0
    private var cardRect: CGRect { NotchGeometry.contentRect(width: contentSize.width, height: contentSize.height, screen: info) }
    /// The card, or an open menu hanging past it: where the pointer is on Perch.
    private func onCard(_ p: NSPoint) -> Bool {
        if cardRect.contains(p) { return true }
        guard let m = menuBox else { return false }
        return CGRect(x: info.frame.midX + m.minX, y: info.frame.maxY - m.maxY, width: m.width, height: m.height).contains(p)
    }
    private var draggedSincePress: Bool { NSPasteboard(name: .drag).changeCount != dragBase }
    /// The button is down and files are on their way somewhere, dragged since it went down.
    private var draggingFiles: Bool {
        NSEvent.pressedMouseButtons & 1 != 0 && draggedSincePress
            && NSPasteboard(name: .drag).canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }
    private func pressedElsewhere() {
        dragBase = NSPasteboard(name: .drag).changeCount
        pressedOutside = machine.phase != .idle && !onCard(NSEvent.mouseLocation)
    }
    private func releasedElsewhere() {
        guard pressedOutside else { return }
        pressedOutside = false
        guard machine.phase != .idle, machine.phase != .onboarding, !holdOpen, !wnHoldsForAccess else { return }
        if draggedSincePress, onCard(NSEvent.mouseLocation) { return }   // dropped on the card
        send(.dismiss)
    }

    /// Another app took the keyboard from the card (Raycast, Spotlight, Command+Tab): you have gone elsewhere, as with a
    /// click outside, so the card makes way rather than cover that app's window. Not during onboarding (you go to System
    /// Settings in the middle of it), nor while a reply is typed or on its way, nor while a new session is being set up:
    /// an app that comes forward by itself must not throw away what you chose and typed. Esc or a click outside closes it.
    private func makeWay() {
        guard machine.phase != .idle, machine.phase != .onboarding, machine.phase != .newSession, !holdOpen, !replyOpen, manageMode.isEmpty, !manageBusy, !feedbackOpen, waitingReply == nil, !wnHoldsForAccess else { return }
        // The Mac's folder picker, just closed: the keyboard comes back to the card, it was not you leaving.
        if Date() < pickingUntil { return }
        // A session just started from the list: the app or terminal Perch brought forward for it is not you going elsewhere.
        if let st = starting, st.fromList, st.state == "starting", Date().timeIntervalSince(st.at) < 8 { return }
        // A press in another app took it: the release decides, so a file dragged from there can still land on the card.
        if NSEvent.pressedMouseButtons != 0 { return }
        send(.dismiss)
    }

    /// A card without the keyboard (the welcome card, a hovered one) never hears it go, so while a card is up Perch looks
    /// a few times a second for a launcher that has it. Twice in a row counts, so an app switch in flight does not.
    private var launcherCheck = (tick: 0, hits: 0)
    private var launcherAsking = false
    /// The question goes to another app through Accessibility, and an app that has not been asked before (Claude's) can take
    /// a second or more to answer, so it is asked off the main thread: the keys and the card go on meanwhile.
    private func watchLaunchers() {
        guard machine.phase != .idle else { launcherCheck = (0, 0); return }
        launcherCheck.tick += 1
        guard launcherCheck.tick % 8 == 0, !launcherAsking else { return }
        launcherAsking = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let launcher = Quiet.launcherOpen()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.launcherAsking = false
                    guard self.machine.phase != .idle else { self.launcherCheck = (0, 0); return }
                    self.launcherCheck.hits = launcher == nil ? 0 : self.launcherCheck.hits + 1
                    if self.launcherCheck.hits >= 2 {
                        if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil { NSLog("Perch: \(launcher ?? "") has the keyboard, the card makes way") }
                        self.launcherCheck.hits = 0; self.makeWay()
                    }
                }
            }
        }
    }

    private func installMouseMonitors() {
        startCursorPolling()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.updateReplyKey() } }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.makeWay() }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in MainActor.assumeIsolated { self?.pressedElsewhere() } }) { mouseMonitors.append(g) }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp, .otherMouseUp], handler: { [weak self] _ in MainActor.assumeIsolated { self?.releasedElsewhere() } }) { mouseMonitors.append(g) }
        // What's new: a release over Got it counts even when WebKit makes no click of it (app.js wnUp).
        if let l = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, self.machine.phase == .whatsNew, e.window === self.panel else { return }
                let p = self.web.convert(e.locationInWindow, from: nil), y = self.web.isFlipped ? p.y : self.web.bounds.height - p.y
                self.web.evaluateJavaScript("window.perch && window.perch.wnUp(\(p.x), \(y))", completionHandler: nil)
            }
            return e
        }) { mouseMonitors.append(l) }
        let handler: (NSEvent?) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.mouseMoved() } }
        movesElsewhere = handler
        menuClosed()
        if let l = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { e in handler(e); return e }) { mouseMonitors.append(l) }
    }

    /// The global mouse-moved monitor costs Perch's own status menu its moves (the highlight lags and skips rows, #149), so
    /// it is off while that menu is open. The cursor polling carries on meanwhile, so hovering the notch still works.
    private var movesElsewhere: ((NSEvent?) -> Void)?
    private var movesMonitor: Any?
    func menuOpened() {
        if let m = movesMonitor { NSEvent.removeMonitor(m); movesMonitor = nil }
    }
    func menuClosed() {
        guard movesMonitor == nil, let handler = movesElsewhere else { return }
        movesMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: handler)
    }
    /// The notch plus a little room for the character beside it.
    private func notchHoverRect() -> CGRect {
        NotchGeometry.hoverRect(for: info, wingsWidth: activityMode == "wings" || activityMode == "sent" ? activitySize.width : 0)
    }

    /// Show Perch on is a screen other than the mouse's, so the resting notch waits there. Resting the cursor on the
    /// top of another screen that opens on hover still brings Perch there; leaving that zone sends it back.
    private var awayForHover = false
    /// When the cursor came into another screen's hover zone, and which screen (while an activity shows it waits a dwell).
    private var detourFrom: (screen: NSScreen, at: Date)?
    /// When the card last closed: for the 700 ms its closing plays, the panel stays where it is.
    private var closedAt = Date.distantPast
    private func followHoverWhileFixed() {
        guard Date().timeIntervalSince(closedAt) > 0.7 else { return }
        let at = NSEvent.mouseLocation, screens = NSScreen.screens, frames = screens.map(\.frame)
        if let i = ScreenPicker.index(of: at, in: frames), screens[i] !== screen, screens[i].notchSize != nil || Prefs.hoverExternal,
           NotchGeometry.hovering(at, frames: frames, index: i, rect: NotchGeometry.hoverRect(for: screens[i].screenInfo)) {
            if detourFrom?.screen !== screens[i] { detourFrom = (screens[i], Date()) }
            guard HoverDetour.leave(enteredAt: detourFrom!.at, now: Date(), activityShowing: activityMode != "") else { return }
            detourFrom = nil; awayForHover = true; place(on: screens[i]); push(); return
        }
        detourFrom = nil
        // Back home once, when the cursor has left the zone it came for and the activity it brought along (asking where
        // home is reads the window list).
        guard awayForHover, hoverTask == nil,
              HoverDetour.goBack(at: at, zone: notchHoverRect(), activity: activityTakesPointer ? activityRect : nil) else { return }
        awayForHover = false
        let home = ScreenChooser.rest()
        if home !== screen { place(on: home); push() }
    }

    /// The cursor is over the notch of the screen it is on. The zone reaches above the screen edge, so a display stacked
    /// above this one must not count: the cursor has to be on this screen itself.
    private func overNotch() -> Bool {
        let at = NSEvent.mouseLocation
        guard notchHoverRect().contains(at), ScreenChooser.under(at)?.frame == info.frame else { return false }
        return info.notchSize != nil || Prefs.hoverExternal
    }

    /// Resting the cursor on the notch for a moment opens the welcome card.
    private func hoverIdle() {
        let inside = overNotch()
        if inside != tabHot { tabHot = inside; web.evaluateJavaScript("window.perch && window.perch.hot(\(inside))", completionHandler: nil) }
        if !inside { hoverLatched = false; hoverTask?.cancel(); hoverTask = nil; return }
        // Not while a button is down (a drag in passing), unless it carries files: brought to the notch, they open the card to drop on.
        if hoverLatched || hoverTask != nil || (NSEvent.pressedMouseButtons != 0 && !draggingFiles) { return }
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            self.hoverTask = nil
            if ProcessInfo.processInfo.environment["PERCH_TRACE"] != nil { NSLog("Perch hover: dwell done") }
            // Not over a launcher that has the keyboard: the card would cover it. It opens once the launcher is gone.
            if self.machine.phase == .idle, self.overNotch(), Quiet.launcherOpen() == nil { self.comeBack(byHover: true) }
        }
    }

    private func mouseMoved() {
        if machine.phase == .idle {
            // The tab (or notch) lives on whichever screen the cursor is on, so an external display gets one too.
            if Prefs.showOn == .mouse { if let under = ScreenChooser.under(), under !== screen { place(on: under); push() } }
            else { followHoverWhileFixed() }
            // Open, the activity takes clicks (its buttons) and resting on it holds it; it does not open the card.
            let onActivity = activityTakesPointer && activityRect.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
            if panel.ignoresMouseEvents == onActivity { panel.ignoresMouseEvents = !onActivity }
            if onActivity {
                hoverTask?.cancel(); hoverTask = nil; hoverLatched = true
                if !tabHot { tabHot = true; web.evaluateJavaScript("window.perch && window.perch.hot(true)", completionHandler: nil) }
                return
            }
            hoverIdle(); return
        }
        let inside = onCard(NSEvent.mouseLocation)
        panel.ignoresMouseEvents = !inside
        // What's new opened by itself and left the keyboard alone; the pointer on it says you are reading it, so the arrows are its.
        if inside, !pointerOnCard, machine.phase == .whatsNew, !panel.isKeyWindow { startKeys(); panel.allowsKey = true; panel.makeKey() }
        if inside, !pointerOnCard, panel.allowsKey, !panel.isKeyWindow, cardTakesKeys { panel.makeKey() }
        pointerOnCard = inside
        // Writing a reply, or words selected to copy, make the card yours: it stays when the pointer wanders off, until a
        // click elsewhere or Esc.
        if openedByHover, !replyOpen, !previewOpen, manageMode.isEmpty, !textSelected, Date().timeIntervalSince(openedAt) > 0.5 {
            // A few points of slack and a quarter second, so drifting off an edge does not slam it shut.
            if inside || cardRect.insetBy(dx: -10, dy: -10).contains(NSEvent.mouseLocation) { leftCardAt = nil }
            else if let t = leftCardAt { if Date().timeIntervalSince(t) > 0.25 { leftCardAt = nil; send(.dismiss); return } }
            else { leftCardAt = Date() }
        }
        if inside != machine.hovering {
            send(.hoverChanged(inside))
            if machine.phase == .open { restartTimer(); push() }
        }
    }
}

/// WKUserContentController retains its handlers; this keeps the controller from being retained by the web view.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}
