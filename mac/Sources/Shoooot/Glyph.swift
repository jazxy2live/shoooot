import AppKit
import ShooootCore
import SwiftUI

/// SwiftUI's `@State` became a macro whose plugin ships only with Xcode. This is the same property
/// wrapper, reachable from the Command Line Tools too.
typealias ViewState = SwiftUI.State

extension Color {
    /// The one loud colour: the car, and whatever is picked.
    static let signal = Color(red: 1.0, green: 0.33, blue: 0.13)
}

enum Glyph {
    @MainActor static let menuBar: NSImage = {
        let width: CGFloat = 24
        let scale = width / Mark.size.width
        let image = NSImage(size: NSSize(width: width, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: 0, y: (18 - Mark.size.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            for path in Mark.streaks + [Mark.star] { context.addPath(path) }
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

/// The logo in one colour, flying the way the car drives.
struct MarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = rect.width / Mark.size.width
        var path = Path()
        for piece in Mark.streaks + [Mark.star] { path.addPath(Path(piece)) }
        return path.applying(CGAffineTransform(translationX: rect.maxX, y: rect.minY).scaledBy(x: -scale, y: scale))
    }
}
