// Screens.swift (v9; from PLUGIN_CLONING_DESK app/BenchUI.swift): the app's windows open on the MacBook Pro's own screen.
// Marko, 22.12.2026: every window on the MacBook Pro screen, never the BenQ. Found by the built-in display, not by "main".
import AppKit

enum Screens {
    struct Screen { let frame: NSRect, visible: NSRect, builtIn: Bool }

    /// Where a window with frame `f` opens. On the built-in screen already: it stays where he put it. No built-in screen
    /// (lid closed): the screen it is on, else the first one. Always fitted inside. `screens` as in NSScreen.screens.
    static func frame(_ f: NSRect, on screens: [Screen]) -> NSRect {
        let on = screens.first { $0.frame.contains(NSPoint(x: f.midX, y: f.midY)) }
        guard let to = screens.first(where: { $0.builtIn }) ?? on ?? screens.first else { return f }
        let v = to.visible
        var r = f
        r.size.width = min(f.width, v.width); r.size.height = min(f.height, v.height)
        if on?.frame != to.frame { r.origin = NSPoint(x: v.midX - r.width / 2, y: v.midY - r.height / 2) }
        r.origin.x = max(v.minX, min(v.maxX - r.width, r.origin.x))
        r.origin.y = max(v.minY, min(v.maxY - r.height, r.origin.y))
        return r
    }

    static func isBuiltIn(_ sc: NSScreen) -> Bool {
        guard let n = sc.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        return CGDisplayIsBuiltin(CGDirectDisplayID(n.uint32Value)) != 0
    }

    /// Before every show of a window.
    static func place(_ w: NSWindow) {
        let f = frame(w.frame, on: NSScreen.screens.map { Screen(frame: $0.frame, visible: $0.visibleFrame, builtIn: isBuiltIn($0)) })
        if f != w.frame { w.setFrame(f, display: true) }
    }
}
