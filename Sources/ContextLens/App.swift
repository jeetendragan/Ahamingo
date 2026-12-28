import AppKit
import Carbon.HIToolbox
import ApplicationServices
import Combine
import SwiftUI

@main
@MainActor
struct ContextLensMain {
    static func main() {
        CardRender.runIfAsked()
        TourRender.runIfAsked()
        SetupTest.runIfAsked()
        FocusCheck.runIfAsked()
        CookieCheck.runIfAsked()
        AskDemo.runIfAsked()
        SiteDemo.runIfAsked()
        EditDemo.runIfAsked()
        KeyCheck.runIfAsked()
        UpdateTest.runIfAsked()
        Updater.renderIfAsked()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    private var statusItem: NSStatusItem?
    private var hotKey: HotKey?
    private var editHotKey: HotKey?
    private var askHotKey: HotKey?
    private let lens = LensController()
    private lazy var editor = EditController(openSettings: { [weak self] in self?.showSettings() })
    private lazy var highlighter = TermHighlighter(lens: lens)
    private lazy var history = HistoryController(lens: lens)
    private lazy var smart: SmartEntry = {
        let s = SmartEntry(lens: lens, editor: editor, openSettings: { [weak self] in self?.showSettings() })
        s.history = history
        return s
    }()
    private var rightClick: RightClick?
    /// Tap vs hold: a press starts a timer; releasing before it fires is a tap (a lookup),
    /// holding past it underlines the terms worth looking up in the front window.
    private var keyDown = false
    private var pressHandled = false
    private var holdTimer: Timer?
    static let holdDelay: TimeInterval = 0.35
    private var settingsWindow: NSWindow?
    private var hintItem: NSMenuItem?
    private var editHintItem: NSMenuItem?
    private var askHintItem: NSMenuItem?
    private var updateItem: NSMenuItem?
    private var updateWatch: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        OneCopy.check()
        OpenSettings.action = { [weak self] in self?.showSettings() }
        let home = HomeModel.shared
        home.closeCard = { [weak self] in self?.lens.closeCard(savedID: $0) }
        home.closePreviews = { [weak self] in self?.lens.closeWindowPreviews() }
        home.preview = { [weak self] vm, url, title in
            guard let self, let frame = settingsWindow?.frame else { return }
            lens.previewFromWindow(url, title: title, focus: vm.focus(for: url), beside: frame)
        }
        NSApp.setActivationPolicy(.accessory)
        Tour.prepareDefaults()
        setupMainMenu()
        setupStatusItem()

        registerHotKey()
        rightClick = RightClick { [weak self] text in
            self?.highlighter.stop()
            self?.smart.trigger(selected: text)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        handleSIGTERM()
        KeyVault.shared.warmUp()
        InteractionLog.shared.begin()
        Metrics.shared.markLaunch(version: version, model: AppSettings.shared.model,
                                  hotkey: HotKeyStatus.shared.registered)
        DebugHarness.install(lens: lens, highlighter: highlighter, editor: editor)
        DebugHarness.smart = smart
        NotificationCenter.default.addObserver(forName: .shortcutChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.registerHotKey() }
        }
        // While the recorder in Settings listens for a new shortcut, the current one must not fire.
        NotificationCenter.default.addObserver(forName: .shortcutRecording, object: nil, queue: .main) { [weak self] note in
            let recording = note.object as? Bool ?? false
            MainActor.assumeIsolated {
                if recording { self?.hotKey = nil; self?.editHotKey = nil; self?.askHotKey = nil } else { self?.registerHotKey() }
            }
        }

        TourWindow.shared.onClose = { [weak self] in self?.windowClosed() }
        FreeSetup.shared.resume()   // engine we installed, and an unfinished download, carry on
        Updater.shared.answering = { [weak self] in self?.lens.answering == true || HomeModel.shared.answering }
        Updater.shared.unsent = { [weak self] in self?.lens.unsent == true || !HomeModel.shared.vm.draft.trimmed.isEmpty }
        Updater.shared.start()
        // First launch: the welcome tour asks for the permissions and sets up the AI.
        guard Tour.done else { return showTour() }

        // Ask for Accessibility permission (needed to read text under the cursor).
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)

        // Opened by hand (Spotlight, Finder, Dock) → show the window. Started at login → stay in the menu bar.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        // Opened by macOS because "Ask Ahamingo" was picked while it wasn't running → only the menu, no window.
        let forService = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == false
        // Opened again by its own update → a word in the menu bar, no window.
        let updated = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["updated"] != nil
        if updated { sayBesideIcon("Updated") }
        if (!atLogin && !forService && !updated) || !AppSettings.shared.isReady {
            showHome()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Metrics.shared.markCleanExit()
        InteractionLog.shared.flush()
        SearXNG.stop()
        FreeSetup.shared.stopEngine()
    }

    /// `kill`/`pkill` (build.sh, Activity Monitor's Quit) sends SIGTERM, which skips applicationWillTerminate.
    /// That's a deliberate quit, not a crash, so note it as a clean exit before going.
    private var termSource: DispatchSourceSignal?
    private func handleSIGTERM() {
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler {
            Metrics.shared.markCleanExit()
            InteractionLog.shared.flush()
            SearXNG.stop()
            FreeSetup.shared.stopEngine()
            exit(0)
        }
        src.resume()
        termSource = src
    }

    /// Opening the app again while it runs (Spotlight, Finder, Dock) shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if TourWindow.shared.window != nil || !Tour.done { showTour(); return false }
        showHome()
        return false
    }

    private func registerHotKey() {
        let sc = AppSettings.shared.shortcut
        hotKey = nil   // unregister the old one first
        let hk = HotKey(keyCode: sc.keyCode, modifiers: sc.modifiers,
                        onPress: { [weak self] in Task { @MainActor in self?.shortcutPressed() } },
                        onRelease: { [weak self] in Task { @MainActor in self?.shortcutReleased() } })
        hotKey = hk
        HotKeyStatus.shared.registered = hk.isRegistered
        hintItem?.title = "Point at text and press \(sc.label)"
        registerEditHotKey()
        registerAskHotKey()
        lensLog.notice("hotkey \(sc.label, privacy: .public) registered=\(hk.isRegistered)")
    }

    private func registerEditHotKey() {
        editHotKey = nil
        HotKeyStatus.shared.editRegistered = true
        let sc = AppSettings.shared.editShortcut
        editHintItem?.isHidden = !AppSettings.shared.editEnabled
        editHintItem?.title = "Select text and press \(sc.label) to edit it"
        guard AppSettings.shared.editEnabled, sc != AppSettings.shared.shortcut else { return }
        // On release, so ⌥⇧ is usually up again before we send ⌘C.
        let hk = HotKey(keyCode: sc.keyCode, modifiers: sc.modifiers, onPress: {},
                        onRelease: { [weak self] in Task { @MainActor in
                            self?.highlighter.stop()
                            self?.editor.trigger()
                        } })
        editHotKey = hk
        HotKeyStatus.shared.editRegistered = hk.isRegistered
        lensLog.notice("edit hotkey \(sc.label, privacy: .public) registered=\(hk.isRegistered)")
    }

    /// Ask: a card that waits for your question about what's under the pointer.
    private func registerAskHotKey() {
        askHotKey = nil
        HotKeyStatus.shared.askRegistered = true
        let s = AppSettings.shared
        let sc = s.askShortcut
        askHintItem?.isHidden = !s.askEnabled
        askHintItem?.title = "Press \(sc.label) to ask your own question about it"
        guard s.askEnabled, sc != s.shortcut, !(s.editEnabled && sc == s.editShortcut) else { return }
        // On release, like the lookup, so the modifiers are up again before we copy a selection.
        let hk = HotKey(keyCode: sc.keyCode, modifiers: sc.modifiers, onPress: {},
                        onRelease: { [weak self] in Task { @MainActor in
                            guard let self else { return }
                            self.highlighter.stop()
                            self.lens.trigger(ask: true, openSettings: { [weak self] in self?.showSettings() })
                        } })
        askHotKey = hk
        HotKeyStatus.shared.askRegistered = hk.isRegistered
        lensLog.notice("ask hotkey \(sc.label, privacy: .public) registered=\(hk.isRegistered)")
    }

    @objc private func showHistory() { history.toggle() }

    private func shortcutPressed() {
        guard !keyDown else { return }   // ignore key repeat
        keyDown = true
        pressHandled = false
        if highlighter.isActive {
            // Pressing again while terms are underlined turns them off.
            highlighter.stop()
            pressHandled = true
            return
        }
        guard AppSettings.shared.holdToHighlight else { return }
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: Self.holdDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.keyDown, !self.pressHandled else { return }
                self.pressHandled = true
                self.highlighter.start(openSettings: { [weak self] in self?.showSettings() })
            }
        }
    }

    private func shortcutReleased() {
        keyDown = false
        holdTimer?.invalidate()
        holdTimer = nil
        guard !pressHandled else { return }
        pressHandled = true
        // One shortcut for everything: a menu of the likely actions (SmartMenu.swift), unless Settings turns it off.
        if SmartSettings.enabled { return smart.trigger() }
        lens.trigger(openSettings: { [weak self] in self?.showSettings() })
    }

    /// Menu-bar-only apps have no main menu, so ⌘V/⌘C/⌘X/⌘A never reach text fields.
    /// A main menu with standard Edit items fixes that (it stays invisible for an accessory app).
    private func setupMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Ahamingo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        NSApp.mainMenu = main
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = FlamingoArt.menuBarImage()

        let menu = NSMenu()
        let title = NSMenuItem(title: "Ahamingo", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        let hint = NSMenuItem(title: "Point at text and press \(AppSettings.shared.shortcut.label)", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        hintItem = hint
        let editHint = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        editHint.isEnabled = false
        menu.addItem(editHint)
        editHintItem = editHint
        let askHint = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        askHint.isEnabled = false
        menu.insertItem(askHint, at: menu.index(of: hint) + 1)
        askHintItem = askHint
        menu.addItem(.separator())

        if Updater.shared.enabled {
            let update = NSMenuItem(title: "", action: #selector(updateClicked), keyEquivalent: "")
            update.target = self
            menu.addItem(update)
            updateItem = update
        }

        let past = NSMenuItem(title: "Previous Chats…", action: #selector(showHistory), keyEquivalent: "")
        past.target = self
        menu.addItem(past)
        let tour = NSMenuItem(title: "Welcome Tour…", action: #selector(showTour), keyEquivalent: "")
        tour.target = self
        menu.addItem(tour)

        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        if TestRun.active {
            menu.addItem(withTitle: "Test run: chats stay out of your own list", action: nil, keyEquivalent: "")
        }
        if DebugHarness.enabled {
            menu.addItem(withTitle: "Test build: other programs can control Ahamingo", action: nil, keyEquivalent: "")
        }
        // Holding ⌥ turns "Settings…" into this.
        let developer = NSMenuItem(title: "Developer…", action: #selector(showDeveloper), keyEquivalent: ",")
        developer.keyEquivalentModifierMask = [.command, .option]
        developer.isAlternate = true
        developer.target = self
        menu.insertItem(developer, at: menu.index(of: settings) + 1)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Ahamingo", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        menu.delegate = self
        menu.autoenablesItems = true
        item.menu = menu
        statusItem = item
        updateWatch = Updater.shared.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.showUpdateState() }
        showUpdateState()
        // While the free AI downloads, the menu bar shows how far it is.
        FreeSetup.shared.onChange = { [weak self] in
            guard let button = self?.statusItem?.button else { return }
            if let p = FreeSetup.shared.overall { button.title = " \(Int(p * 100))%"; button.imagePosition = .imageLeading }
            else { button.title = "" }
        }
    }

    private func showUpdateState() {
        let u = Updater.shared
        updateItem?.title = switch u.phase {
        case .installing: "Updating…"
        case .checking: "Checking for Updates…"
        case .idle: u.available.map { "Update to \($0.version)…" } ?? "Check for Updates…"
        }
        updateItem?.image = u.available == nil ? nil : UpdateDot.image
        if let button = statusItem?.button { UpdateDot.show(u.dot, on: button) }
        if u.unannounced, sayBesideIcon("Update available") { u.markAnnounced() }
    }

    @objc private func updateClicked() { Updater.shared.clicked() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { item !== updateItem || Updater.shared.phase == .idle }

    /// The dot has done its job once the menu was opened. The line in the menu stays.
    func menuDidClose(_ menu: NSMenu) { Updater.shared.markSeen() }

    /// A few words beside the menu bar icon that go away by themselves. Nothing pops up or takes the keyboard, and a click
    /// opens the menu as always. False when there's no room for them now: other words, or the model's download, are there.
    @discardableResult private func sayBesideIcon(_ words: String) -> Bool {
        guard let button = statusItem?.button, FreeSetup.shared.overall == nil, button.title.isEmpty else { return false }
        UpdateDot.say(words, on: button)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if button.title == " " + words { button.title = "" }
            self?.showUpdateState()   // something may have been waiting for the room
        }
        return true
    }

    /// Opening the app: the main screen, ready for a question, once the AI is set up.
    private func showHome() {
        let ready = AppSettings.shared.isReady, wasOpen = settingsWindow?.isVisible == true
        homeFirst = ready
        if ready, !wasOpen { HomeModel.shared.welcome() }
        showSettings()
        homeFirst = false
        if ready { NotificationCenter.default.post(name: .showSettingsSection, object: SettingsSection.chats) }
    }
    private var homeFirst = false

    @objc func showSettings() {
        if settingsWindow == nil {
            let initial: SettingsSection = AppSettings.shared.isReady ? (homeFirst ? .chats : .general) : .ai
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(initial: initial)))
            window.title = "Ahamingo"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.setContentSize(SettingsView.size)
            window.delegate = self
            window.contentMinSize = SettingsView.least
            window.center()
            window.setFrameAutosaveName("main")
            HomeModel.shared.attach(window)
            settingsWindow = window
        } else if !homeFirst {
            NotificationCenter.default.post(name: .showSettingsSection, object: nil)
        }
        // Behave like a normal app (Dock icon, ⌘Tab) while the window is open.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        FloatingCards.lower(FloatingCards.all)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showDeveloper() {
        showSettings()
        NotificationCenter.default.post(name: .showSettingsSection, object: SettingsSection.developer)
    }

    /// Coming back to Settings (Dock, ⌘Tab) puts it in front of the cards again.
    func applicationDidBecomeActive(_ notification: Notification) {
        guard let w = settingsWindow, w.isVisible else { return }
        FloatingCards.lower(FloatingCards.all)
        w.orderFront(nil)
    }

    func applicationDidResignActive(_ notification: Notification) { FloatingCards.restore(FloatingCards.all) }

    func windowDidMiniaturize(_ notification: Notification) { FloatingCards.restore(FloatingCards.all) }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === settingsWindow else { return }
        FloatingCards.restore(FloatingCards.all)
        HomeModel.shared.windowClosed()
        windowClosed()
    }

    @objc func showTour() { TourWindow.shared.show() }

    /// Back to menu-bar only once neither the settings nor the tour is open.
    private func windowClosed() {
        DispatchQueue.main.async { [weak self] in
            guard self?.settingsWindow?.isVisible != true, TourWindow.shared.window == nil else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }
}

/// Opens Ahamingo's settings window. The gear buttons in cards, previews, and the edit bar call it.
@MainActor enum OpenSettings {
    static var action: () -> Void = {}
    static func now() { action() }
}

/// Two copies of Ahamingo (say, an old build in another folder) share one bundle ID, so one set of permissions, settings,
/// keys and history, and would fight over the shortcuts. So only one runs: opening the other offers to switch.
enum OneCopy {
    @MainActor static func check() {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let id = Bundle.main.bundleIdentifier else { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.processIdentifier != me }
        guard let other = others.first else { return }
        let theirs = other.localizedName ?? "Ahamingo", mine = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Ahamingo"
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "\(theirs) is already running"
        a.informativeText = "Only one can run at a time: they share the same shortcuts, settings and history. Switch to \(mine)?"
        a.addButton(withTitle: "Switch to \(mine)")
        a.addButton(withTitle: "Keep \(theirs)")
        guard a.runModal() == .alertFirstButtonReturn else { exit(0) }
        for o in others { o.terminate() }
        let until = Date().addingTimeInterval(5)
        while others.contains(where: { !$0.isTerminated }) && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        for o in others where !o.isTerminated { o.forceTerminate() }
    }
}
