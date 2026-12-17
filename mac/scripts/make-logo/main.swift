// Draws every version of the logo from Sources/ShooootCore/Mark.swift. Run scripts/make-logo.sh.
import AppKit

let root = URL(filePath: CommandLine.arguments[1])
let orange = NSColor(red: 1, green: 0.33, blue: 0.13, alpha: 1)

// The Mac icon

func icon(_ pixels: Int) -> Data {
    let side = CGFloat(pixels)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    context.translateBy(x: 0, y: side)
    context.scaleBy(x: side / 1024, y: -side / 1024)
    // Apple's grid: an 824pt tile centred on a 1024pt canvas.
    context.setFillColor(orange.cgColor)
    context.addPath(CGPath(
        roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil))
    context.fillPath()

    let width: CGFloat = 590
    context.translateBy(x: (1024 - width) / 2 - 8, y: (1024 - width * 0.56) / 2)
    context.scaleBy(x: width / 100, y: width / 100)
    let fade = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        colors: [0, 0.6, 1].map { CGColor(gray: 1, alpha: $0) }.map { $0.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)! } as CFArray,
        locations: [0, 0.6, 1])!
    for streak in Mark.streaks {
        context.saveGState()
        context.addPath(streak)
        context.clip()
        context.drawLinearGradient(
            fade, start: CGPoint(x: streak.boundingBox.minX, y: 0), end: CGPoint(x: streak.boundingBox.maxX, y: 0), options: [])
        context.restoreGState()
    }
    context.setFillColor(.white)
    context.addPath(Mark.star)
    context.fillPath()
    return rep.representation(using: .png, properties: [:])!
}

let iconset = FileManager.default.temporaryDirectory.appending(path: "shoooot-\(getpid()).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try icon(points).write(to: iconset.appending(path: "icon_\(points)x\(points).png"))
    try icon(points * 2).write(to: iconset.appending(path: "icon_\(points)x\(points)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(filePath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", root.appending(path: "mac/Resources/Shoooot.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try FileManager.default.removeItem(at: iconset)

// Android's

/// `color` is six hex digits. The mark is centred and `width` wide on a square canvas.
func vector(dp: Int, canvas: Double, width: Double, height: Double? = nil, color: String, fades: Bool) -> String {
    let height = height ?? canvas
    let scale = width / 100
    func path(_ path: CGPath, gradient: Bool) -> String {
        guard gradient else {
            return "        <path android:fillColor=\"#\(color)\" android:pathData=\"\(Mark.pathData(path))\" />"
        }
        return """
                    <path android:pathData="\(Mark.pathData(path))">
                        <aapt:attr name="android:fillColor">
                            <gradient android:type="linear" android:startX="\(path.boundingBox.minX)" android:startY="0" android:endX="\(path.boundingBox.maxX)" android:endY="0">
                                <item android:offset="0" android:color="#00\(color)" />
                                <item android:offset="0.6" android:color="#99\(color)" />
                                <item android:offset="1" android:color="#FF\(color)" />
                            </gradient>
                        </aapt:attr>
                    </path>
            """
    }
    return """
        <?xml version="1.0" encoding="utf-8"?>
        <!-- Made by mac/scripts/make-logo.sh. -->
        <vector xmlns:android="http://schemas.android.com/apk/res/android"
            xmlns:aapt="http://schemas.android.com/aapt"
            android:width="\(dp)dp" android:height="\(Int(Double(dp) * height / canvas))dp"
            android:viewportWidth="\(canvas)" android:viewportHeight="\(height)">
            <group android:translateX="\((canvas - width) / 2)" android:translateY="\((height - width * 0.56) / 2)" android:scaleX="\(scale)" android:scaleY="\(scale)">
        \((Mark.streaks.map { path($0, gradient: fades) } + [path(Mark.star, gradient: false)]).joined(separator: "\n"))
            </group>
        </vector>

        """
}

let drawables = root.appending(path: "android/app/src/main/res/drawable")
for (name, text) in [
    // Launchers may crop to the middle 66 of 108.
    ("ic_launcher_foreground", vector(dp: 108, canvas: 108, width: 56, color: "FFFFFF", fades: true)),
    ("ic_launcher_monochrome", vector(dp: 108, canvas: 108, width: 56, color: "FFFFFF", fades: false)),
    ("ic_notice", vector(dp: 24, canvas: 24, width: 22, color: "FFFFFF", fades: false)),
    ("glyph", vector(dp: 120, canvas: 100, width: 100, height: 56, color: "FF5421", fades: true)),
] {
    try text.write(to: drawables.appending(path: name + ".xml"), atomically: true, encoding: .utf8)
}
