import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: AppModel!
    private var director: Director!
    private var showEverything: HotKey!
    private var sendCopied: HotKey!
    private var dragWatcher: DragWatcher!
    private var statusItem: NSStatusItem!
    private var windows: [String: NSWindow] = [:]
    private var copiedFlash: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            model = try AppModel()
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Shoooot can't open its storage"
            alert.runModal()
            return NSApp.terminate(nil)
        }

        NSApp.mainMenu = Self.editMenu()
        director = Director(model: model)
        director.onPair = { [weak self] in self?.showPairing() }
        director.onSettings = { [weak self] in self?.showSettings() }
        director.onCopied = { [weak self] in self?.flashCopied() }
        showEverything = HotKey("shortcut", standard: .showEverything) { [weak self] in self?.director.toggle() }
        sendCopied = HotKey("sendShortcut", standard: .sendCopied) { [weak self] in self?.director.call() }
        dragWatcher = DragWatcher(
            onApproach: { [weak self] in self?.director.comeAndCatch() },
            onRelease: { [weak self] in self?.director.missedCatch() })

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        statusItem.button?.imagePosition = .imageLeading
        keepUpdated { [weak self] in self?.drawStatusItem() }

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)

        if !model.isPaired { showPairing() }
    }

    /// Opening the app again, say from Spotlight, is a way back in if the menu bar is crowded.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if model.isPaired { director.show() } else { showPairing() }
        return false
    }

    @objc private func didWake() { model.engine?.reconnect() }

    // Menu bar

    private func drawStatusItem() {
        let count = model.unseen
        guard let button = statusItem.button, copiedFlash == nil else { return }
        button.image = Glyph.menuBar
        button.title = count > 0 ? " \(count)" : ""
        button.setAccessibilityLabel(count > 0 ? "Shoooot, \(count) new" : "Shoooot")
    }

    private func flashCopied() {
        copiedFlash?.cancel()
        statusItem.button?.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
        statusItem.button?.title = " Copied"
        copiedFlash = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            copiedFlash = nil
            drawStatusItem()
        }
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        guard event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true else {
            return director.toggle()
        }
        let menu = NSMenu()
        let show = menu.addItem(withTitle: "Show Everything", action: #selector(showShelf), keyEquivalent: "")
        show.badge = NSMenuItemBadge(string: showEverything.shortcut.label)
        menu.addItem(withTitle: "Clear Everything", action: model.shelf.items.isEmpty ? nil : #selector(clearShelf), keyEquivalent: "")
        menu.addItem(.separator())
        let send = menu.addItem(withTitle: "Send to Phone", action: #selector(callCar), keyEquivalent: "")
        send.badge = NSMenuItemBadge(string: sendCopied.shortcut.label)
        let waiting = model.outgoing.items.count
        menu.addItem(
            withTitle: waiting > 0 ? "\(waiting) waiting for your phone"
                : model.isPhoneListening ? "\(model.phoneName) is listening" : "Open Shoooot on your phone to connect",
            action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Pair a Phone…", action: #selector(showPairing), keyEquivalent: "")
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Shoooot", action: #selector(NSApplication.terminate), keyEquivalent: "")
        for item in menu.items where item.action != #selector(NSApplication.terminate) { item.target = self }

        // Attaching the menu only for this click keeps plain clicks opening the shelf.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func callCar() { director.call() }
    @objc private func showShelf() { director.show() }
    @objc private func clearShelf() { model.remove(model.shelf.items) }

    // Windows

    @objc private func showPairing() {
        director.hide()
        model.justPaired = nil
        open("pair", title: "Pair a Phone") { 
            PairView(
                model: model, sendShortcut: sendCopied.shortcut.label, showShortcut: showEverything.shortcut.label
            ) { [weak self] in self?.windows["pair"]?.close() }
         }
    }

    @objc private func showSettings() {
        director.hide()
        open("settings", title: "Shoooot Settings") {
            SettingsView(model: model, showEverything: showEverything, sendCopied: sendCopied) { [weak self] in self?.showPairing() }
        }
    }

    private func open(_ id: String, title: String, @ViewBuilder content: () -> some View) {
        if windows[id]?.isVisible != true {
            let controller = NSHostingController(rootView: content())
            // Lets the window grow and shrink with what's in it.
            controller.sizingOptions = .preferredContentSize
            let window = NSWindow(contentViewController: controller)
            window.title = title
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            windows[id] = window
        }
        NSApp.activate()
        windows[id]?.makeKeyAndOrderFront(nil)
    }

    /// Never shown, but without it ⌘C and ⌘V do nothing in text fields.
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        let main = NSMenu()
        for menu in [NSMenu(title: "Shoooot"), edit, window] {
            let item = main.addItem(withTitle: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
        }
        return main
    }
}

/// Runs `body` now and again whenever anything observable it read changes.
@MainActor
func keepUpdated(_ body: @escaping @MainActor () -> Void) {
    withObservationTracking(body) {
        Task { @MainActor in keepUpdated(body) }
    }
}
