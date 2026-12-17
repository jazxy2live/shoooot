import AppKit

/// Notices when something is being dragged towards the top right corner of the screen, so the car
/// can come out and catch it. Watching the mouse needs no permission.
@MainActor
final class DragWatcher {
    static let reach = NSSize(width: 340, height: 230)

    private let onApproach: () -> Void
    private let onRelease: () -> Void
    private var monitors: [Any] = []
    private let board = NSPasteboard(name: .drag)
    /// Changes when a drag starts, which is how a drag differs from selecting text or moving a window.
    private var lastDrag: Int
    private var isComing = false

    init(onApproach: @escaping () -> Void, onRelease: @escaping () -> Void) {
        self.onApproach = onApproach
        self.onRelease = onRelease
        lastDrag = board.changeCount
        watch(.leftMouseDown) { [weak self] in
            guard let self else { return }
            lastDrag = board.changeCount
            isComing = false
        }
        watch(.leftMouseDragged) { [weak self] in self?.moved() }
        watch(.leftMouseUp) { [weak self] in
            guard let self, isComing else { return }
            isComing = false
            self.onRelease()
        }
    }

    private func watch(_ events: NSEvent.EventTypeMask, _ run: @escaping @MainActor () -> Void) {
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { _ in MainActor.assumeIsolated(run) }) {
            monitors.append(monitor)
        }
    }

    private func moved() {
        let mouse = NSEvent.mouseLocation
        guard !isComing, let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }),
            mouse.x > screen.frame.maxX - Self.reach.width, mouse.y > screen.frame.maxY - Self.reach.height,
            board.changeCount != lastDrag, board.availableType(from: Parcel.dropTypes) != nil
        else { return }
        isComing = true
        onApproach()
    }
}
