import AppKit

/// The files picked in Finder, if Finder is what you're looking at.
enum FinderSelection {
    /// Nil when Finder isn't in front, nothing is picked, or macOS wasn't given permission to ask.
    @MainActor
    static func files() async -> [URL]? {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder", await mayAsk() else { return nil }
        var problem: NSDictionary?
        guard let answer = script?.executeAndReturnError(&problem), problem == nil, answer.numberOfItems > 0 else { return nil }
        return (1...answer.numberOfItems).compactMap { answer.atIndex($0)?.stringValue }.map { URL(filePath: $0) }
    }

    @MainActor
    static let script = NSAppleScript(source: """
        tell application "Finder" to set chosen to (selection as alias list)
        set chosenPaths to {}
        repeat with one in chosen
            set end of chosenPaths to POSIX path of (contents of one)
        end repeat
        return chosenPaths
        """)

    /// The first time, macOS asks whether Shoooot may talk to Finder. That waits for an answer, so
    /// it happens away from the main thread.
    private static func mayAsk() async -> Bool {
        await withCheckedContinuation { next in
            DispatchQueue.global(qos: .userInitiated).async {
                let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
                let status = AEDeterminePermissionToAutomateTarget(finder.aeDesc, typeWildCard, typeWildCard, true)
                next.resume(returning: status == noErr)
            }
        }
    }
}
