import AppKit
import ShooootCore
import SwiftUI

/// Floats over everything, including fullscreen apps, and never takes the keyboard.
private final class RoadPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class RoadHostingView<Content: View>: NSHostingView<Content> {
    var onHover: (Bool) -> Void = { _ in }
    var onDrop: (NSPasteboard) -> Void = { _ in }

    /// Buttons should work on the first click, though the panel is never the key window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Anything but our own prints can be dropped on the car.
    private func isWelcome(_ drag: NSDraggingInfo) -> Bool { drag.draggingSource == nil }

    override func draggingEntered(_ drag: NSDraggingInfo) -> NSDragOperation {
        guard isWelcome(drag) else { return [] }
        onHover(true)
        return .copy
    }

    override func draggingUpdated(_ drag: NSDraggingInfo) -> NSDragOperation { isWelcome(drag) ? .copy : [] }
    override func draggingExited(_ drag: NSDraggingInfo?) { onHover(false) }
    override func prepareForDragOperation(_ drag: NSDraggingInfo) -> Bool { isWelcome(drag) }

    override func performDragOperation(_ drag: NSDraggingInfo) -> Bool {
        onDrop(drag.draggingPasteboard)
        return true
    }
}

/// Sends the car out when things arrive, or when asked, and home again when it's done.
@MainActor
final class Director {
    var onPair: () -> Void = {}
    var onSettings: () -> Void = {}
    var onCopied: () -> Void = {}

    let stage = Stage()
    private let model: AppModel
    private let panel: RoadPanel
    private var queue: [String] = []
    private var printing: Task<Void, Never>?
    private var leaving: Task<Void, Never>?
    private var screen: NSScreen?

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(model: AppModel) {
        self.model = model
        panel = RoadPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Saying so out loud makes the window catch the mouse where nothing is drawn, too. Otherwise a
        // file dropped between the car and its trailer would fall through to whatever is behind.
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.setAccessibilityLabel("Shoooot")

        let content = RoadHostingView(rootView: RoadView(model: model, stage: stage, actions: actions))
        content.sizingOptions = []
        content.registerForDraggedTypes(Parcel.dropTypes)
        content.onHover = { [weak self] in self?.hovered($0) }
        content.onDrop = { [weak self] in self?.send(from: $0) }
        panel.contentView = content

        watchCopies()
        model.onIncoming = { [weak self] in self?.incoming() }
        model.onArrival = { [weak self] in self?.arrived($0) }
        model.onDelivery = { [weak self] in self?.delivered($0, kept: $1) }
        keepUpdated { [weak self] in
            guard let self else { return }
            let present = Set(model.shelf.items.map(\.id))
            clearMissing(present)
        }
    }

    // Arrivals

    private func incoming() {
        // The car sets off while the bytes are still in the air.
        work()
    }

    private func arrived(_ item: ShelfItem) {
        guard !stage.printed.contains(item.id), !queue.contains(item.id) else { return }
        queue.append(item.id)
        work()
    }

    private func work() {
        leaving?.cancel()
        guard printing == nil else { return }
        printing = Task {
            // It can print while it waits. Otherwise let it finish its errand first.
            if stage.mode == .catching, stage.isWaiting { stage.mode = .arrivals }
            while stage.mode == .catching { try? await Task.sleep(for: .milliseconds(100)) }
            if stage.mode == .hidden { await driveIn(.arrivals, in: 0.5) }
            while !queue.isEmpty { await printNext() }
            stage.isPrinting = false
            stage.isMoving = false
            printing = nil
            wasUsed = false
            leaveLater()
        }
    }

    private func driveIn(_ mode: Stage.Mode, in seconds: Double) async {
        chooseScreen()
        stage.mode = mode
        stage.printed = []
        stage.progress = [:]
        place()
        panel.orderFrontRegardless()
        panel.alphaValue = 1
        await roll(from: PrinterCar.size.width + RoadLayout.edge, to: 0, in: seconds, .easeOut(duration: seconds))
    }

    private func printNext() async {
        let id = queue.removeFirst()
        guard let item = model.shelf.item(id), !stage.printed.contains(id) else { return }
        let pace = reduceMotion ? 0 : min(0.5, max(0.16, 2.2 / Double(queue.count + 1)))
        stage.progress[id] = 0
        stage.printed.insert(id, at: 0)
        place()
        // Lets the empty slot render, so there is something to animate from.
        try? await Task.sleep(for: .milliseconds(20))

        stage.isPrinting = true
        stage.isMoving = true
        withAnimation(reduceMotion ? nil : .linear(duration: pace)) {
            stage.progress[id] = 1
            stage.distance += RoadLayout.width(of: item) + RoadLayout.gap
        }
        try? await Task.sleep(for: .seconds(pace))
    }

    // Leaving by itself

    /// Something was copied, opened or dragged since the last print.
    private var wasUsed = false
    private var isDragging = false

    private func used() {
        wasUsed = true
        model.unseen = 0
        leaveLater()
    }

    /// Goes soon once it has been of use, and gives you time if it hasn't. Counts from the last
    /// moment the mouse was on it, so it never leaves from under your hand.
    private func leaveLater() {
        leaving?.cancel()
        guard stage.mode == .arrivals || stage.mode == .everything || stage.isWaiting, printing == nil else { return }
        let hasReason = !stage.printed.isEmpty || stage.isWaiting
        let patience: Double = wasUsed || !hasReason ? 20 : 120
        leaving = Task {
            var quiet = 0.0
            while quiet < patience {
                try? await Task.sleep(for: .seconds(0.5))
                if Task.isCancelled { return }
                quiet = isDragging || panel.frame.contains(NSEvent.mouseLocation) ? 0 : quiet + 0.5
            }
            if stage.mode == .catching, carried > 0, model.isPhoneListening {
                await speedAway()
            } else {
                await driveOff(in: 0.5)
            }
        }
    }

    // To the phone

    /// How many things it has taken since it was called.
    private var carried = 0

    /// Calls the car to take things to the phone. Files picked in Finder go right away, and so does
    /// something just copied. With neither, the car waits for things to be dropped on it, and calling
    /// again sends whatever was copied.
    func call() {
        guard model.isPaired else { return onPair() }
        let isFirstCall = !stage.isWaiting
        if isFirstCall {
            carried = 0
            wasUsed = false
            lastPicked = []
            let wasHidden = stage.mode == .hidden
            stage.isWaiting = true
            say(nil)
            if wasHidden { Task { await driveIn(.catching, in: 0.28) } }
        }
        // Not held up by the car driving in.
        Task {
            if let picked = await FinderSelection.files() {
                guard picked != lastPicked else {
                    say("I've sent those. Pick something new.")
                    return leaveLater()
                }
                lastPicked = picked
                // Copying them as well shouldn't send them twice.
                if hasFreshCopy { lastCopySent = NSPasteboard.general.changeCount }
                send { Parcel.sources(picked) }
            } else if !isFirstCall || hasFreshCopy {
                sendCopied()
            } else {
                say("Drop things on me")
                leaveLater()
            }
        }
    }

    /// What was picked in Finder at the last call, for as long as the car is out.
    private var lastPicked: [URL] = []

    // When something was last copied. Only the count is looked at, never what it is.
    private var copiedAt = Date.distantPast
    private var seenCopy = NSPasteboard.general.changeCount
    /// Our own: something from the phone, which shouldn't go straight back.
    private var ownCopy: Int?

    private func watchCopies() {
        Task { [weak self] in
            while let self {
                noteCopy()
                try? await Task.sleep(for: .seconds(1), tolerance: .seconds(0.5))
            }
        }
    }

    private func noteCopy() {
        let copied = NSPasteboard.general
        guard copied.changeCount != seenCopy else { return }
        seenCopy = copied.changeCount
        copiedAt = .now
    }

    /// Copied within the last minute and not sent yet. What was copied earlier has probably been
    /// forgotten about, and what a password manager copied is never sent without asking twice.
    private var hasFreshCopy: Bool {
        noteCopy()
        let copied = NSPasteboard.general
        return copiedAt.timeIntervalSinceNow > -60 && copied.changeCount != lastCopySent && copied.changeCount != ownCopy
            && copied.types?.contains(.init("org.nspasteboard.ConcealedType")) != true
            && copied.availableType(from: Parcel.dropTypes) != nil
    }

    /// Which copy went last. The number changes each time something is copied, even the same thing.
    private var lastCopySent: Int?

    /// Sends what was copied, once, however often it's asked to.
    func sendCopied() {
        let copied = NSPasteboard.general
        guard copied.changeCount != lastCopySent else {
            say("I've sent that one. Copy something new.")
            return leaveLater()
        }
        lastCopySent = copied.changeCount
        send(from: copied, isCopy: true)
    }

    private static let invitation = "Drop things on me"

    private var errand: Task<Void, Never>?
    private var isSending = false

    /// Something is being dragged this way.
    func comeAndCatch() {
        guard stage.mode == .hidden, errand == nil else { return }
        say("Drop it on me")
        Task { await driveIn(.catching, in: 0.28) }
    }

    /// Let go of somewhere else.
    func missedCatch() {
        Task {
            // A drop on the car is reported a moment after the mouse button.
            try? await Task.sleep(for: .seconds(0.5))
            if stage.mode == .catching, !stage.isWaiting, !isSending { await driveOff(in: 0.3) }
        }
    }

    private func hovered(_ isOver: Bool) {
        guard !isSending else { return }
        stage.isPrinting = isOver
        if stage.mode != .catching, !stage.isWaiting { say(isOver ? "Drop it on me" : nil) }
    }

    /// Sends what's on a pasteboard, with the car to show for it.
    func send(from board: NSPasteboard, isCopy: Bool = false) {
        send(isCopy: isCopy) { try await Parcel.unpack(board) }
    }

    private func send(isCopy: Bool = false, _ unpack: @escaping @MainActor () async throws -> [Parcel.Source]) {
        guard model.isPaired else { return onPair() }
        isSending = true
        leaving?.cancel()
        let previous = errand
        errand = Task {
            await previous?.value
            isSending = true
            let before = carried
            let (message, isOnItsWay) = await load(unpack)
            // Nothing went, so it may be tried again.
            if isCopy, carried == before { lastCopySent = nil }

            if stage.mode == .hidden {
                say(message)
                await driveIn(.catching, in: 0.28)
            }
            say(message)
            stage.isPrinting = false
            if stage.isWaiting {
                // Sent already. The car stays in case there's more.
                isSending = false
                errand = nil
                if isOnItsWay { wasUsed = true }
                leaveLater()
                return
            }
            try? await Task.sleep(for: .seconds(isOnItsWay ? 0.7 : 3))
            isSending = false
            errand = nil
            if stage.mode != .catching {
                if stage.bubble == message { say(nil) }
            } else if isOnItsWay {
                await speedAway()
            } else {
                await driveOff(in: 0.4)
            }
        }
    }

    /// Sends everything that can go, and says how it went.
    private func load(_ unpack: @MainActor () async throws -> [Parcel.Source]) async -> (message: String, isOnItsWay: Bool) {
        var sent = 0
        var refusals: [Parcel.Refusal] = []
        do {
            for source in try await unpack() {
                do {
                    try await model.send(source())
                    sent += 1
                } catch let refusal as Parcel.Refusal {
                    refusals.append(refusal)
                }
            }
        } catch Parcel.Refusal.nothing {
            return ("Copy something first.", false)
        } catch {
            return ("I couldn't read that.", false)
        }

        carried += sent
        let why = refusals.contains(.tooBig) ? "over 10 MB" : "a folder"
        if sent == 0 {
            return (refusals.contains(.tooBig) ? "Over 10 MB. That's too heavy for me." : "I can't carry folders. Zip it first.", false)
        }
        guard model.isPhoneListening else { return ("Saved. Open Shoooot on your phone to get it.", false) }
        if !refusals.isEmpty { return ("Took \(sent). Left \(refusals.count): \(why).", true) }
        if stage.isWaiting { return (carried == 1 ? "Got it! Any more?" : "That's \(carried) sent! Any more?", true) }
        return ("Off to \(model.phoneName)!", true)
    }

    private func delivered(_ meta: ItemMeta, kept: Bool) {
        guard !kept else { return }
        Task {
            if stage.mode == .hidden { await driveIn(.catching, in: 0.28) }
            say("Your phone couldn't save \(meta.name.isEmpty ? "that" : meta.name).")
            try? await Task.sleep(for: .seconds(3.5))
            say(nil)
            if stage.mode == .catching, !isSending { await driveOff(in: 0.4) }
        }
    }

    private func say(_ words: String?) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { stage.bubble = words }
        if let words { AccessibilityNotification.Announcement(words).post() }
    }

    /// Away to the left, where the phone must be.
    private func speedAway() async {
        stage.isWaiting = false
        let distance: CGFloat = 620
        var frame = panel.frame
        frame.origin.x -= distance - PrinterCar.size.width
        frame.size.width += distance - PrinterCar.size.width
        panel.setFrame(frame, display: true)
        withAnimation(.easeOut(duration: 0.12)) {
            stage.isSpeedingAway = true
            stage.bubble = nil
        }
        // Finish talking, then go.
        try? await Task.sleep(for: .seconds(0.13))
        if !reduceMotion {
            stage.isMoving = true
            withAnimation(.timingCurve(0.6, 0, 0.9, 0.6, duration: 0.6)) {
                stage.offset = -distance
                stage.distance += distance
            }
            try? await Task.sleep(for: .seconds(0.6))
        }
        panel.orderOut(nil)
        stage.isMoving = false
        stage.isSpeedingAway = false
        stage.offset = 0
        stage.mode = .hidden
    }

    // On request

    func toggle() {
        switch stage.mode {
        case .hidden: show()
        case .arrivals: stage.printed.count < all.count ? show() : hide()
        case .everything: hide()
        case .catching: show()
        }
    }

    /// Brings out everything from the last 24 hours.
    func show() {
        leaving?.cancel()
        guard stage.mode != .everything else { return }
        let wasHidden = stage.mode == .hidden
        stage.mode = .everything
        stage.printed = all.filter { !queue.contains($0) }
        stage.progress = Dictionary(uniqueKeysWithValues: stage.printed.map { ($0, 1) })
        model.unseen = 0
        stage.isWaiting = false
        say(nil)
        if wasHidden {
            chooseScreen()
            place()
            stage.offset = panel.frame.width
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            Task { await roll(from: panel.frame.width, to: 0, in: 0.32, .easeOut(duration: 0.32)) }
        } else {
            place()
        }
        wasUsed = false
        leaveLater()
    }

    func hide() {
        guard stage.mode != .hidden else { return }
        model.unseen = 0
        Task { await driveOff(in: 0.2) }
    }

    private var all: [String] { model.shelf.items.map(\.id) }

    private func driveOff(in seconds: Double) async {
        guard stage.mode != .hidden else { return }
        leaving?.cancel()
        leaving = nil
        stage.mode = .hidden
        stage.isWaiting = false
        await roll(from: 0, to: panel.frame.width, in: seconds, .easeIn(duration: seconds))
        // Something may have called it back while it was leaving.
        guard stage.mode == .hidden else { return }
        panel.orderOut(nil)
        stage.printed = []
        stage.progress = [:]
        stage.bubble = nil
        model.selection = []
    }

    /// Moves the car and everything behind it.
    private func roll(from start: CGFloat, to end: CGFloat, in seconds: Double, _ animation: Animation) async {
        stage.offset = reduceMotion ? 0 : start
        guard !reduceMotion else { return }
        stage.isMoving = true
        try? await Task.sleep(for: .milliseconds(20))
        withAnimation(animation) {
            stage.offset = end
            stage.distance += start - end
        }
        try? await Task.sleep(for: .seconds(seconds))
        if printing == nil || queue.isEmpty { stage.isMoving = false }
    }

    private func clearMissing(_ present: Set<String>) {
        guard stage.printed.contains(where: { !present.contains($0) }) else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            stage.printed.removeAll { !present.contains($0) }
        }
        stage.progress = stage.progress.filter { present.contains($0.key) }
        if stage.printed.isEmpty, stage.mode == .arrivals, printing == nil { hide() }
        Task {
            try? await Task.sleep(for: .seconds(0.25))
            if stage.mode != .hidden { place() }
        }
    }

    // The window

    private func chooseScreen() {
        let mouse = NSEvent.mouseLocation
        screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? .main
    }

    /// Top right, and no wider than it has to be: whatever is beside it stays clickable.
    private func place() {
        guard let screen else { return }
        stage.maxPrints = (screen.frame.width * 0.7).rounded()
        let groups = Shelf.groups(of: model.shelf.items.filter { stage.printed.contains($0.id) })
        let full = Dictionary(uniqueKeysWithValues: stage.printed.map { ($0, CGFloat(1)) })
        var prints = min(stage.maxPrints, RoadLayout.width(of: groups, full))
        if stage.mode == .everything, groups.isEmpty { prints = RoadLayout.emptySlip + RoadLayout.gap }
        let width = PrinterCar.size.width + prints + RoadLayout.edge + 12
        // Below the menu bar, or below the notch when the menu bar is hidden.
        let top = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        panel.setFrame(
            NSRect(x: screen.frame.maxX - width, y: top - RoadLayout.height, width: width, height: RoadLayout.height),
            display: true)
    }

    // What prints do

    private var actions: PrintActions {
        PrintActions(
            copy: { [weak self] in self?.copy($0) },
            open: { [weak self] in self?.open($0) },
            save: { [weak self] in self?.save($0) },
            keep: { [weak self] in self?.keep([$0]) },
            reveal: { [weak self] items in
                guard let self else { return }
                NSWorkspace.shared.activateFileViewerSelecting(items.map(model.shelf.fileURL))
                used()
            },
            remove: { [weak self] in self?.model.remove($0) },
            dragBegan: { [weak self] in
                self?.isDragging = true
                // Out of the way of whatever is underneath. The window has to stay for the drag to live.
                self?.panel.alphaValue = 0
            },
            dragEnded: { [weak self] dropped in
                guard let self else { return }
                isDragging = false
                panel.alphaValue = 1
                if dropped {
                    model.selection = []
                    used()
                }
            },
            close: { [weak self] in self?.hide() },
            sendCopied: { [weak self] in self?.sendCopied() },
            pair: { [weak self] in self?.onPair() },
            settings: { [weak self] in self?.onSettings() }
        )
    }

    private func open(_ item: ShelfItem) {
        guard item.isReady else { return }
        if let link = item.link ?? item.linkInText {
            NSWorkspace.shared.open(link)
        } else if item.hasFile {
            NSWorkspace.shared.open(model.shelf.fileURL(for: item))
        }
        used()
    }

    private func copy(_ item: ShelfItem) {
        guard item.isReady else { return }
        let board = NSPasteboard.general
        board.clearContents()
        if item.hasFile {
            let url = model.shelf.fileURL(for: item)
            let entry = NSPasteboardItem()
            entry.setString(url.absoluteString, forType: .fileURL)
            // Pasting into Claude Code or a chat box wants pixels, not a path.
            if item.meta.kind == .image, let png = Self.png(at: url) { entry.setData(png, forType: .png) }
            board.writeObjects([entry])
        } else {
            board.setString(item.meta.text ?? "", forType: .string)
        }
        ownCopy = board.changeCount
        onCopied()
        used()
        stage.copied = item.id
        Task {
            try? await Task.sleep(for: .seconds(1))
            if stage.copied == item.id { stage.copied = nil }
        }
    }

    private static func png(at url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        return NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }

    private func save(_ items: [ShelfItem]) {
        let saved = keep(items)
        if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
    }

    /// Copies things to Downloads, where nothing cleans them up. Returns where they went.
    @discardableResult
    private func keep(_ items: [ShelfItem]) -> [URL] {
        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return [] }
        var saved: [URL] = []
        for item in items where item.hasFile && item.isReady {
            let source = model.shelf.fileURL(for: item)
            let stem = source.deletingPathExtension().lastPathComponent
            let ext = source.pathExtension.isEmpty ? "" : ".\(source.pathExtension)"
            var target = downloads.appending(path: source.lastPathComponent)
            var copy = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = downloads.appending(path: "\(stem) \(copy)\(ext)")
                copy += 1
            }
            do {
                try FileManager.default.copyItem(at: source, to: target)
                saved.append(target)
                stage.kept.insert(item.id)
            } catch {
                NSApp.activate()
                NSAlert(error: error).runModal()
                return saved
            }
        }
        guard !saved.isEmpty else { return [] }
        used()
        let message = saved.count == 1 ? "Saved to Downloads." : "Saved \(saved.count) to Downloads."
        say(message)
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if stage.bubble == message { say(nil) }
        }
        return saved
    }
}
