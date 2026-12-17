import SwiftUI

extension Color {
    static let paper = Color.white
    static let ink = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let road = Color(red: 0.16, green: 0.17, blue: 0.19)
    fileprivate static let cream = Color(red: 0.97, green: 0.94, blue: 0.88)
}

/// A little 911 towing a printer. Faces left; prints come out of the slot at the back.
struct PrinterCar: View {
    static let size = CGSize(width: 240, height: 126)

    /// How far it has rolled, in points. Turns the wheels.
    let distance: CGFloat
    let isMoving: Bool
    let isPrinting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            Capsule().fill(Color.ink).frame(width: 24, height: 3).offset(x: 160, y: 110)
            TimelineView(.animation(minimumInterval: 1 / 40, paused: !isMoving || reduceMotion)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                let bump = isMoving && !reduceMotion ? 0.8 : 0
                ZStack(alignment: .topLeading) {
                    printer.offset(x: 178, y: sin(time * 31 + 1) * bump)
                    Sports911().offset(x: 2, y: 64 + sin(time * 37) * bump)
                }
            }
            FuchsWheel(size: 27, distance: distance).offset(x: 24.5, y: 99)
            FuchsWheel(size: 27, distance: distance).offset(x: 114.5, y: 99)
            FuchsWheel(size: 22, distance: distance).offset(x: 196, y: 104)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    // The printer

    private var printer: some View {
        ZStack(alignment: .topLeading) {
            // Blank paper, waiting its turn.
            RoundedRectangle(cornerRadius: 2).fill(Color.paper)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.black.opacity(0.14)))
                .frame(width: 34, height: 28)
                .rotationEffect(.degrees(5))
                .offset(x: 13, y: isPrinting ? 9 : 2)
                .animation(.easeInOut(duration: 0.25), value: isPrinting)

            UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 7, bottomTrailingRadius: 7, topTrailingRadius: 10)
                .fill(Color.cream)
                .overlay(alignment: .bottom) { Rectangle().fill(.black.opacity(0.1)).frame(height: 8).padding(.bottom, 4) }
                .frame(width: 60, height: 96)
                .offset(y: 18)
            MarkShape().fill(Color.signal).frame(width: 38, height: 21.3).offset(x: 10, y: 54)

            TimelineView(.periodic(from: .now, by: 0.18)) { context in
                let isLit = !isPrinting || Int(context.date.timeIntervalSinceReferenceDate / 0.18) % 2 == 0
                Circle().fill(isLit ? Color(red: 0.2, green: 0.78, blue: 0.4) : .black.opacity(0.2)).frame(width: 5, height: 5)
            }
            .offset(x: 13, y: 30)

            // Where prints come out.
            Capsule().fill(Color.ink).frame(width: 6, height: 78).offset(x: 55, y: 26)
        }
    }
}

/// The classic Turbo, side on, in a space 170 wide and 62 tall with the road at the bottom.
/// Its wheels are drawn separately, because they turn and the body bounces.
private struct Sports911: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let guardsRed = Color(red: 0.86, green: 0.07, blue: 0.1)
    private static let shade = Color(red: 0.66, green: 0.03, blue: 0.07)
    private static let glass = Color(red: 0.85, green: 0.93, blue: 0.98)

    var body: some View {
        ZStack(alignment: .topLeading) {
            whaleTail
            Body911().fill(LinearGradient(colors: [Self.guardsRed, Self.guardsRed, Self.shade], startPoint: .top, endPoint: .bottom))
            details.clipShape(Body911())
            windows
            lamps
            // Race number.
            Circle().fill(.white).frame(width: 18, height: 18)
                .overlay(Text("911").font(.system(size: 8, weight: .black)).foregroundStyle(Color.ink).fixedSize())
                .offset(x: 71, y: 28)
            Capsule().fill(Color.ink.opacity(0.75)).frame(width: 6, height: 1.8).offset(x: 90, y: 27.5)
            stroke(Color.ink, 1.6) { path in
                path.move(to: CGPoint(x: 7, y: 47.5))
                path.addQuadCurve(to: CGPoint(x: 15, y: 47), control: CGPoint(x: 11.5, y: 51.5))
            }
        }
        .frame(width: 170, height: 62, alignment: .topLeading)
    }

    private var whaleTail: some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: 132, y: 19))
                path.addQuadCurve(to: CGPoint(x: 168, y: 15), control: CGPoint(x: 150, y: 18.5))
                path.addLine(to: CGPoint(x: 168, y: 19))
                path.addQuadCurve(to: CGPoint(x: 152, y: 29), control: CGPoint(x: 156, y: 22))
                path.closeSubpath()
            }
            .fill(Self.shade)
            // Its black rubber lip.
            stroke(.ink, 3.4) { path in
                path.move(to: CGPoint(x: 141, y: 17.8))
                path.addQuadCurve(to: CGPoint(x: 168, y: 13.5), control: CGPoint(x: 156, y: 17.2))
            }
        }
    }

    /// Everything that belongs inside the bodywork.
    private var details: some View {
        ZStack(alignment: .topLeading) {
            // Arches, then the hip that swells over the rear one.
            Circle().fill(Color.ink).frame(width: 31, height: 31).offset(x: 20.5, y: 33)
            Circle().fill(Color.ink).frame(width: 32, height: 32).offset(x: 110, y: 32.5)
            stroke(.white.opacity(0.35), 1.4) { path in
                path.move(to: CGPoint(x: 103, y: 41))
                path.addCurve(to: CGPoint(x: 151, y: 37), control1: CGPoint(x: 108, y: 26), control2: CGPoint(x: 138, y: 24))
            }
            stroke(.white.opacity(0.35), 1.2) { path in
                path.move(to: CGPoint(x: 22, y: 27))
                path.addQuadCurve(to: CGPoint(x: 54, y: 25.5), control: CGPoint(x: 36, y: 25))
            }
            // Door.
            stroke(.black.opacity(0.32), 0.9) { path in
                path.move(to: CGPoint(x: 60, y: 24))
                path.addQuadCurve(to: CGPoint(x: 63, y: 49), control: CGPoint(x: 57.5, y: 38))
                path.move(to: CGPoint(x: 99, y: 24))
                path.addQuadCurve(to: CGPoint(x: 96, y: 49), control: CGPoint(x: 102.5, y: 38))
            }
            // Sill, and the black strips along the bumpers.
            Rectangle().fill(Color.ink).frame(width: 62, height: 4).offset(x: 50, y: 50)
            Rectangle().fill(Color.ink).frame(width: 19, height: 2.2).offset(x: 0, y: 42.5)
            Rectangle().fill(Color.ink).frame(width: 26, height: 2.2).offset(x: 144, y: 42.5)
        }
        .frame(width: 170, height: 62, alignment: .topLeading)
    }

    private var windows: some View {
        ZStack(alignment: .topLeading) {
            Windows911().fill(Self.glass)
            stroke(.white.opacity(0.9), 2.5) { path in
                path.move(to: CGPoint(x: 103, y: 21))
                path.addLine(to: CGPoint(x: 108, y: 14.5))
            }
            Windows911().stroke(Color.ink, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            stroke(.ink, 2.6) { path in
                path.move(to: CGPoint(x: 96, y: 9.5))
                path.addLine(to: CGPoint(x: 99, y: 23))
            }
            // Who's driving.
            TimelineView(.periodic(from: .now, by: 0.14)) { context in
                let isBlinking = !reduceMotion && Int(context.date.timeIntervalSinceReferenceDate / 0.14) % 26 == 0
                HStack(spacing: 4) {
                    ForEach(0..<2, id: \.self) { _ in
                        Capsule().fill(Color.ink).frame(width: 4, height: isBlinking ? 1.5 : 8).frame(height: 8)
                    }
                }
            }
            .offset(x: 76, y: 12.5)
            // Door mirror.
            UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 2, bottomTrailingRadius: 1, topTrailingRadius: 1)
                .fill(Self.guardsRed)
                .overlay(UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 2, bottomTrailingRadius: 1, topTrailingRadius: 1).strokeBorder(Color.ink, lineWidth: 0.8))
                .frame(width: 7, height: 5.5).offset(x: 62, y: 18.5)
        }
    }

    private var lamps: some View {
        ZStack(alignment: .topLeading) {
            Ellipse().fill(Color(red: 1, green: 0.97, blue: 0.82))
                .overlay(Ellipse().strokeBorder(Color(white: 0.75), lineWidth: 1.3))
                .frame(width: 10, height: 12.5).rotationEffect(.degrees(24)).offset(x: 8, y: 25.5)
            Capsule().fill(Color(red: 1, green: 0.62, blue: 0.1)).frame(width: 7, height: 2.8).offset(x: 4.5, y: 39)
            HStack(spacing: 0) {
                Color(red: 1, green: 0.62, blue: 0.1).frame(width: 2.5)
                Color(red: 1, green: 0.25, blue: 0.2)
            }
            .frame(width: 9, height: 4.5).clipShape(RoundedRectangle(cornerRadius: 1.2))
            .overlay(RoundedRectangle(cornerRadius: 1.2).strokeBorder(Color.ink.opacity(0.5), lineWidth: 0.6))
            .offset(x: 156, y: 35.5)
        }
    }

    private func stroke(_ color: Color, _ width: CGFloat, _ draw: (inout Path) -> Void) -> some View {
        Path(draw).stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}

/// Lamps high on the wings, an upright screen, then one unbroken line from roof to tail.
private struct Body911: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 3, y: 46))
            path.addLine(to: CGPoint(x: 3, y: 40))
            path.addQuadCurve(to: CGPoint(x: 13, y: 26.5), control: CGPoint(x: 5, y: 30))
            path.addQuadCurve(to: CGPoint(x: 30, y: 23.5), control: CGPoint(x: 20, y: 23))
            path.addQuadCurve(to: CGPoint(x: 55, y: 22), control: CGPoint(x: 43, y: 24.5))
            path.addLine(to: CGPoint(x: 70, y: 9))
            path.addCurve(to: CGPoint(x: 97, y: 5.5), control1: CGPoint(x: 75, y: 5), control2: CGPoint(x: 87, y: 4))
            path.addCurve(to: CGPoint(x: 150, y: 25.5), control1: CGPoint(x: 117, y: 8.5), control2: CGPoint(x: 134, y: 18))
            path.addCurve(to: CGPoint(x: 165, y: 38), control1: CGPoint(x: 159, y: 28), control2: CGPoint(x: 164, y: 32))
            path.addLine(to: CGPoint(x: 167, y: 41))
            path.addLine(to: CGPoint(x: 167, y: 46))
            path.addQuadCurve(to: CGPoint(x: 159, y: 53), control: CGPoint(x: 167, y: 53))
            path.addLine(to: CGPoint(x: 11, y: 53))
            path.addQuadCurve(to: CGPoint(x: 3, y: 46), control: CGPoint(x: 3, y: 53))
            path.closeSubpath()
        }
    }
}

/// Door glass and rear quarter glass, ending in a point.
private struct Windows911: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 60, y: 22.8))
            path.addLine(to: CGPoint(x: 73, y: 11))
            path.addCurve(to: CGPoint(x: 97, y: 8.8), control1: CGPoint(x: 78, y: 8), control2: CGPoint(x: 88, y: 7.8))
            path.addCurve(to: CGPoint(x: 126, y: 21), control1: CGPoint(x: 109, y: 10.5), control2: CGPoint(x: 119, y: 15.5))
            path.addQuadCurve(to: CGPoint(x: 121, y: 22.8), control: CGPoint(x: 126, y: 22.8))
            path.closeSubpath()
        }
    }
}

/// Five polished petals.
private struct FuchsWheel: View {
    let size: CGFloat
    let distance: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Color.ink)
            Circle().strokeBorder(Color(white: 0.82), lineWidth: size * 0.05).padding(size * 0.14)
            ForEach(0..<5, id: \.self) { petal in
                Ellipse().fill(Color(white: 0.86))
                    .frame(width: size * 0.17, height: size * 0.3)
                    .offset(y: -size * 0.19)
                    .rotationEffect(.degrees(Double(petal) * 72))
            }
            Circle().fill(Color(white: 0.86)).frame(width: size * 0.2, height: size * 0.2)
            Circle().fill(Color.ink).frame(width: size * 0.09, height: size * 0.09)
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(-Double(distance) / (size * .pi) * 360))
    }
}

/// Paper torn off along the bottom.
struct SlipShape: InsettableShape {
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> SlipShape { SlipShape(inset: inset + amount) }

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: inset, dy: inset)
        let teeth = max(1, (rect.width / 8).rounded())
        let step = rect.width / teeth
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            for tooth in stride(from: teeth - 1, through: 0, by: -1) {
                path.addLine(to: CGPoint(x: rect.minX + (tooth + 0.5) * step, y: rect.maxY - 4))
                path.addLine(to: CGPoint(x: rect.minX + tooth * step, y: rect.maxY))
            }
            path.closeSubpath()
        }
    }
}
