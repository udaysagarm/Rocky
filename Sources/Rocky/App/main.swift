import AppKit
import SwiftUI
import Combine
import RockyCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let appState = AppState.shared
    private let settingsStore = SettingsStore.shared
    private var statusItem: NSStatusItem!
    private var cancellables = Set<AnyCancellable>()

    private var setupWindow: NSWindow?
    private var practiceWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var enrollmentWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMenuBar()
        appState.start()
        observeStatus()

        if !settingsStore.settings.setupCompleted {
            openSetup(resetProgress: false)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.deactivateGestureMode(reason: "app quitting")
        appState.setSetupCameraActive(false)
        appState.setPracticeActive(false)
        appState.setEnrollmentActive(false)
        appState.activation.stopMonitoring()
    }

    // MARK: - Menu bar (spec §5.4)

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateMenuBarIcon(pulse: false)
        rebuildMenu()
    }

    private func observeStatus() {
        appState.$isGestureModeActive
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.updateMenuBarIcon(pulse: true)
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        appState.$cameraAuthorized
            .combineLatest(appState.$accessibilityAuthorized, appState.$cameraError)
            .sink { [weak self] _, _, _ in
                self?.updateMenuBarIcon(pulse: false)
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        settingsStore.$settings
            .sink { [weak self] _ in
                self?.updateMenuBarIcon(pulse: false)
                self?.rebuildMenu()
            }
            .store(in: &cancellables)
    }

    /// Still outline when idle, filled hand with active indicator when active, warning badge on permission problem.
    /// Brief pulse on activation/deactivation; never animates continuously (spec §5.4).
    private func updateMenuBarIcon(pulse: Bool) {
        guard let btn = statusItem?.button else { return }
        let style = settingsStore.settings.menuBarIconStyle
        let symbolName: String
        let desc: String
        switch appState.status {
        case .idle:
            symbolName = style == .hand ? "hand.raised" : "hand.wave"
            desc = "\(Brand.name) — Idle"
        case .active:
            symbolName = style == .hand ? "hand.raised.fill" : "hand.wave.fill"
            desc = "\(Brand.name) — Gesture mode active"
        case .permissionProblem:
            symbolName = "exclamationmark.triangle.fill"
            desc = "\(Brand.name) — Permission needed"
        }

        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: desc)?.withSymbolConfiguration(cfg)
        img?.isTemplate = (appState.status != .active)
        btn.image = img
        btn.contentTintColor = (appState.status == .active) ? .systemGreen : nil

        if pulse && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && settingsStore.settings.animationIntensity != .minimal {
            btn.alphaValue = 0.35
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                btn.animator().alphaValue = 1.0
            }
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        let s = settingsStore.settings

        let statusTitle: String
        switch appState.status {
        case .idle: statusTitle = "\(Brand.name) — Idle"
        case .active: statusTitle = "\(Brand.name) — Listening (Camera On)"
        case .permissionProblem(let msg): statusTitle = "⚠︎ \(msg)"
        }
        let header = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let shortcutHint = NSMenuItem(
            title: "Shortcut: \(ShortcutDisplay.summary(for: s.activationShortcut, mode: s.activationMode))",
            action: nil,
            keyEquivalent: ""
        )
        shortcutHint.isEnabled = false
        menu.addItem(shortcutHint)

        menu.addItem(.separator())

        // Menu-bar fallback activation (always available — spec §6.3)
        let toggleTitle = appState.isGestureModeActive ? "Turn Gesture Mode Off" : "Turn Gesture Mode On"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(toggleGestureMode), keyEquivalent: "g")
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(.separator())

        let practiceItem = NSMenuItem(title: "Practice Mode…", action: #selector(openPracticeAction), keyEquivalent: "p")
        practiceItem.target = self
        menu.addItem(practiceItem)

        let enrollItem = NSMenuItem(title: "Calibrate Gestures…", action: #selector(openEnrollmentAction), keyEquivalent: "")
        enrollItem.target = self
        menu.addItem(enrollItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let setupTitle = s.setupCompleted ? "Setup Guide…" : "Resume Setup…"
        let setupItem = NSMenuItem(title: setupTitle, action: #selector(openSetupAction), keyEquivalent: "")
        setupItem.target = self
        menu.addItem(setupItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit \(Brand.name)", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    // MARK: - Actions & Windows

    @objc private func toggleGestureMode() {
        appState.toggleGestureMode(source: "menu-bar")
    }

    @objc private func openPracticeAction() { openPractice() }
    @objc private func openEnrollmentAction() { openEnrollment() }
    @objc private func openSettingsAction() { openSettings() }
    @objc private func openSetupAction() { openSetup(resetProgress: false) }
    @objc private func quitApp() { NSApp.terminate(nil) }

    func openSetup(resetProgress: Bool) {
        if resetProgress {
            settingsStore.settings.setupCompleted = false
            settingsStore.settings.setupStep = .welcome
        }
        if let w = setupWindow {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = SetupView(
            appState: appState,
            settingsStore: settingsStore,
            onOpenEnrollment: { [weak self] in self?.openEnrollment() },
            onFinished: { [weak self] in
                self?.setupWindow?.close()
                self?.setupWindow = nil
            }
        )
        let w = makeWindow(title: "\(Brand.name) Setup", size: NSSize(width: 640, height: 590), view: view)
        w.delegate = self
        setupWindow = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openPractice() {
        if let w = practiceWindow {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = PracticeModeView(appState: appState, settingsStore: settingsStore)
        let w = makeWindow(title: "\(Brand.name) — Practice Mode", size: NSSize(width: 820, height: 560), view: view, resizable: true)
        w.delegate = self
        practiceWindow = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openEnrollment() {
        if let w = enrollmentWindow {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = EnrollmentView(
            appState: appState,
            settingsStore: settingsStore,
            enrollmentStore: appState.enrollmentStore
        ) { [weak self] _ in
            self?.enrollmentWindow?.close()
            self?.enrollmentWindow = nil
        }
        let w = makeWindow(title: "\(Brand.name) — Personal Gesture Calibration", size: NSSize(width: 660, height: 590), view: view)
        w.delegate = self
        enrollmentWindow = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openSettings() {
        if let w = settingsWindow {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = SettingsView(
            appState: appState,
            settingsStore: settingsStore,
            onOpenPractice: { [weak self] in self?.openPractice() },
            onOpenEnrollment: { [weak self] in self?.openEnrollment() },
            onRedoSetup: { [weak self] in
                self?.settingsWindow?.close()
                self?.openSetup(resetProgress: true)
            }
        )
        let w = makeWindow(title: "\(Brand.name) Settings", size: NSSize(width: 560, height: 470), view: view)
        w.delegate = self
        settingsWindow = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeWindow<V: View>(title: String, size: NSSize, view: V, resizable: Bool = false) -> NSWindow {
        var mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { mask.insert(.resizable) }
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: mask, backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: view)
        w.center()
        return w
    }
}

extension AppDelegate: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow else { return }
        if w === setupWindow {
            setupWindow = nil
            appState.setSetupCameraActive(false)
            appState.isTestingActivationInSetup = false
        } else if w === practiceWindow {
            practiceWindow = nil
            appState.setPracticeActive(false)
        } else if w === settingsWindow {
            settingsWindow = nil
            appState.activation.cancelRecording()
        } else if w === enrollmentWindow {
            enrollmentWindow = nil
            appState.setEnrollmentActive(false)
        }
    }
}

// Entry point
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
