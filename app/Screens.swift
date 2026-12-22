// Screens.swift (v9; from PLUGIN_CLONING_DESK app/BenchUI.swift): the app's windows open on the MacBook Pro's own screen.
// Marko, 22.12.2026: every window on the MacBook Pro screen, never the BenQ. Found by the built-in display, not by "main".
import AppKit

enum Screens {
    struct Screen { let frame: NSRect, visible: NSRect, builtIn: Bool }

    /// Where a window with frame `f` opens. `screens` in the order of NSScreen.screens.
    static func frame(_ f: NSRect, on screens: [Screen]) -> NSRect {
        guard let v = screens.first?.visible else { return f }
        return NSRect(x: v.midX - f.width / 2, y: v.midY - f.height / 2, width: f.width, height: f.height)
    }
}
