import CoreGraphics

/// The logo: a shooting star from the side, flying right. Every version of it comes from here.
/// Coordinates run down the page, as in SVG, in a box 100 wide and 56 tall.
public enum Mark {
    public static let size = CGSize(width: 100, height: 56)

    /// A soft five-pointed star, one point leading.
    public static var star: CGPath {
        let center = CGPoint(x: 71.5, y: 28)
        let corners = (0..<10).map { index in
            let angle = CGFloat(index) * .pi / 5
            let reach: CGFloat = index.isMultiple(of: 2) ? 29.5 : 14.8
            return CGPoint(x: center.x + cos(angle) * reach, y: center.y + sin(angle) * reach)
        }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: (corners[9].x + corners[0].x) / 2, y: (corners[9].y + corners[0].y) / 2))
        for index in 0..<10 {
            path.addArc(
                tangent1End: corners[index], tangent2End: corners[(index + 1) % 10],
                radius: index.isMultiple(of: 2) ? 3.6 : 2)
        }
        path.closeSubpath()
        return path
    }

    /// What it leaves behind. Drawn fading out to the left where there's room for that.
    public static var streaks: [CGPath] {
        [(14, 43, 10.5, 7), (0, 51, 28, 9), (20, 43, 45.5, 7)].map { (from: CGFloat, to: CGFloat, y: CGFloat, height: CGFloat) in
            CGPath(
                roundedRect: CGRect(x: from, y: y - height / 2, width: to - from, height: height),
                cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
        }
    }

    /// Path data for SVG and Android vector drawables.
    public static func pathData(_ path: CGPath) -> String {
        var data = ""
        func point(_ p: CGPoint) -> String {
            [p.x, p.y].map { String(Double(($0 * 100).rounded() / 100)) }.joined(separator: ",")
        }
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint: data += "M" + point(element.points[0])
            case .addLineToPoint: data += "L" + point(element.points[0])
            case .addQuadCurveToPoint: data += "Q" + point(element.points[0]) + " " + point(element.points[1])
            case .addCurveToPoint: data += "C" + (0..<3).map { point(element.points[$0]) }.joined(separator: " ")
            case .closeSubpath: data += "Z"
            @unknown default: break
            }
        }
        return data
    }
}
