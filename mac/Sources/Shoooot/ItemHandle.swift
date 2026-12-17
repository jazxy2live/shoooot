import AppKit
import ShooootCore
import SwiftUI

/// Sits over a card or a label and turns the mouse into clicks, menus and real file drags.
struct ItemHandle: NSViewRepresentable {
    /// What a drag starting here carries.
    let dragged: () -> [ShelfItem]
    let fileURL: (ShelfItem) -> URL
    let actions: PrintActions
    var onClick: () -> Void = {}
    var onDoubleClick: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
    var menu: () -> NSMenu? = { nil }

    func makeNSView(context: Context) -> HandleView { HandleView(handle: self) }
    func updateNSView(_ view: HandleView, context: Context) { view.handle = self }

    final class HandleView: NSView, NSDraggingSource {
        var handle: ItemHandle
        private var mouseDown: NSEvent?

        init(handle: ItemHandle) {
            self.handle = handle
            super.init(frame: .zero)
            // .activeAlways because this app is never the active one.
            addTrackingArea(NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseEntered(with event: NSEvent) { handle.onHover(true) }
        override func mouseExited(with event: NSEvent) { handle.onHover(false) }
        override func menu(for event: NSEvent) -> NSMenu? { handle.menu() }

        override func mouseDown(with event: NSEvent) { mouseDown = event }

        override func mouseUp(with event: NSEvent) {
            guard mouseDown != nil else { return }
            mouseDown = nil
            event.clickCount == 2 ? handle.onDoubleClick() : handle.onClick()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = mouseDown else { return }
            let distance = hypot(
                event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y)
            guard distance > 4 else { return }
            mouseDown = nil

            let items = handle.dragged().filter(\.isReady)
            guard !items.isEmpty else { return }
            let center = convert(start.locationInWindow, from: nil)
            let session = beginDraggingSession(with: items.map { dragItem($0, around: center) }, event: start, source: self)
            session.draggingFormation = items.count > 1 ? .stack : .none
            session.animatesToStartingPositionsOnCancelOrFail = true
        }

        private func dragItem(_ item: ShelfItem, around center: NSPoint) -> NSDraggingItem {
            let writer: NSPasteboardWriting
            let image: NSImage
            if item.hasFile {
                let url = handle.fileURL(item)
                writer = url as NSURL
                image = item.thumb.flatMap(NSImage.init(data:)) ?? NSWorkspace.shared.icon(forFile: url.path)
            } else {
                let text = item.meta.text ?? ""
                writer = item.link.map { $0 as NSURL } ?? text as NSString
                image = Self.picture(of: text)
            }
            let scale = min(1, 120 / max(image.size.width, image.size.height, 1))
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let entry = NSDraggingItem(pasteboardWriter: writer)
            entry.setDraggingFrame(
                NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height),
                contents: image)
            return entry
        }

        private static func picture(of text: String) -> NSImage {
            let line = String(text.prefix(60).prefix { $0 != "\n" })
            let string = NSAttributedString(
                string: line, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.textColor])
            let size = NSSize(width: min(220, string.size().width) + 16, height: 26)
            return NSImage(size: size, flipped: false) { rect in
                NSColor.textBackgroundColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
                string.draw(in: rect.insetBy(dx: 8, dy: 5))
                return true
            }
        }

        /// Copy only. Finder would otherwise move files off the shelf, as both are on one disk.
        func draggingSession(
            _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
        ) -> NSDragOperation { context == .outsideApplication ? .copy : [] }

        func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
            handle.onHover(false)
        }

        func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
            if let window, window.alphaValue > 0, !window.frame.contains(screenPoint) { handle.actions.dragBegan() }
        }

        func draggingSession(
            _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
        ) { handle.actions.dragEnded(!operation.isEmpty) }
    }
}
