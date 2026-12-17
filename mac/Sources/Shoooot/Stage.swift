import AppKit
import Observation
import ShooootCore

/// What the road looks like at this moment. `Director` moves it; `RoadView` draws it.
@MainActor @Observable
final class Stage {
    /// `.catching` is the car by itself, here to take something to the phone.
    enum Mode { case hidden, arrivals, everything, catching }

    var mode = Mode.hidden
    /// Ids lying on the road, newest first.
    var printed: [String] = []
    /// How far each one is out of the printer, 0 to 1.
    var progress: [String: CGFloat] = [:]
    /// How far off the right edge of the screen everything is.
    var offset: CGFloat = 0
    /// How far the car has rolled.
    var distance: CGFloat = 0
    var isMoving = false
    var isPrinting = false
    /// The widest the prints may get before they scroll.
    var maxPrints: CGFloat = 800
    /// What the car is saying.
    var bubble: String?
    /// Called out to take things to the phone, and staying for more.
    var isWaiting = false
    /// Off to the phone, leaving the road behind.
    var isSpeedingAway = false
    /// Saved to Downloads, so safe from being cleaned up.
    var kept: Set<String> = []
    /// The slip that was just copied.
    var copied: String?
}

/// Sizes are worked out here, not measured, so the window can make room before anything moves.
@MainActor
enum RoadLayout {
    static let printHeight: CGFloat = 124
    static let roadHeight: CGFloat = 30
    static let gap: CGFloat = 8
    static let groupGap: CGFloat = 18
    static let edge: CGFloat = 14
    static let topRoom: CGFloat = 12
    static let bottomRoom: CGFloat = 14
    static let shortestGroup: CGFloat = 78
    static let emptySlip: CGFloat = 250
    static let height = topRoom + PrinterCar.size.height + roadHeight + bottomRoom

    static func width(of item: ShelfItem) -> CGFloat {
        switch item.meta.kind {
        case .text: return 190
        case .link: return 190
        case .file: return 108
        case .image: return min(230, max(58, printHeight * (item.aspect ?? 0.6))).rounded()
        }
    }

    static func width(of group: [ShelfItem], _ progress: [String: CGFloat]) -> CGFloat {
        let out = group.map { progress[$0.id] ?? 0 }
        let prints = zip(group, out).reduce(0) { $0 + (width(of: $1.0) + gap) * $1.1 }
        return max(prints, shortestGroup * min(1, out.reduce(0, +)))
    }

    static func width(of groups: [[ShelfItem]], _ progress: [String: CGFloat]) -> CGFloat {
        let gaps = groups.dropLast().reduce(0) { $0 + groupGap * min(1, progress[$1.last!.id] ?? 0) }
        return groups.reduce(gaps) { $0 + width(of: $1, progress) }
    }
}
