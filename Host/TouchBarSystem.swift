// TouchBarSystem.swift: every undocumented call GoobBar's host makes, in one place (see docs/seam.md).
// All are looked up at run time; when one is missing the call does nothing, and `missing` says which.
import AppKit

enum TouchBarSystem {
    private static let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    /// Names of the private calls that weren't found on this system (empty when all are there).
    static var missing: [String] {
        var m: [String] = []
        for s in ["DFRElementSetControlStripPresenceForIdentifier", "DFRSystemModalShowsCloseBoxWhenFrontMost"] where dlsym(dfr, s) == nil { m.append(s) }
        for s in ["presentSystemModalTouchBar:placement:systemTrayItemIdentifier:", "minimizeSystemModalTouchBar:", "dismissSystemModalTouchBar:"]
            where class_getClassMethod(NSTouchBar.self, NSSelectorFromString(s)) == nil { m.append("NSTouchBar." + s) }
        for s in ["addSystemTrayItem:", "removeSystemTrayItem:"] where !NSTouchBarItem.responds(to: NSSelectorFromString(s)) {
            m.append("NSTouchBarItem." + s)
        }
        return m
    }

    /// DFRElementSetControlStripPresenceForIdentifier: show or hide a registered tray item in the Control Strip.
    static func setControlStripPresence(_ id: String, _ on: Bool) {
        typealias F = @convention(c) (NSString, Bool) -> Void
        if let s = dlsym(dfr, "DFRElementSetControlStripPresenceForIdentifier") { unsafeBitCast(s, to: F.self)(id as NSString, on) }
    }

    /// DFRSystemModalShowsCloseBoxWhenFrontMost: whether a system modal bar gets a ✕ at its left edge.
    static func showCloseBox(_ on: Bool) {
        typealias F = @convention(c) (Bool) -> Void
        if let s = dlsym(dfr, "DFRSystemModalShowsCloseBoxWhenFrontMost") { unsafeBitCast(s, to: F.self)(on) }
    }

    /// +[NSTouchBar presentSystemModalTouchBar:placement:systemTrayItemIdentifier:]: the bar over every app's bar.
    /// Placement 1 covers the Control Strip as well. Older systems call it …FunctionBar….
    static func present(_ bar: NSTouchBar, trayId: String) {
        typealias F = @convention(c) (AnyObject, Selector, NSTouchBar, Int64, NSString) -> Void
        call(["presentSystemModalTouchBar:placement:systemTrayItemIdentifier:",
              "presentSystemModalFunctionBar:placement:systemTrayItemIdentifier:"]) { imp, cls, sel in
            unsafeBitCast(imp, to: F.self)(cls, sel, bar, 1, trayId as NSString)
        }
    }

    /// +[NSTouchBar minimizeSystemModalTouchBar:]: fold the bar into its tray item (the regular bar shows again).
    static func minimize(_ bar: NSTouchBar) {
        typealias F = @convention(c) (AnyObject, Selector, NSTouchBar) -> Void
        call(["minimizeSystemModalTouchBar:", "minimizeSystemModalFunctionBar:", "dismissSystemModalTouchBar:", "dismissSystemModalFunctionBar:"]) { imp, cls, sel in
            unsafeBitCast(imp, to: F.self)(cls, sel, bar)
        }
    }

    /// +[NSTouchBar dismissSystemModalTouchBar:]: take the bar away altogether (on quit).
    static func dismiss(_ bar: NSTouchBar) {
        typealias F = @convention(c) (AnyObject, Selector, NSTouchBar) -> Void
        call(["dismissSystemModalTouchBar:", "dismissSystemModalFunctionBar:"]) { imp, cls, sel in
            unsafeBitCast(imp, to: F.self)(cls, sel, bar)
        }
    }

    /// +[NSTouchBarItem addSystemTrayItem:]: register an item for the Control Strip.
    static func addTrayItem(_ item: NSTouchBarItem) {
        let sel = NSSelectorFromString("addSystemTrayItem:")
        if NSTouchBarItem.responds(to: sel) { NSTouchBarItem.perform(sel, with: item) }
    }

    /// +[NSTouchBarItem removeSystemTrayItem:].
    static func removeTrayItem(_ item: NSTouchBarItem) {
        let sel = NSSelectorFromString("removeSystemTrayItem:")
        if NSTouchBarItem.responds(to: sel) { NSTouchBarItem.perform(sel, with: item) }
    }

    private static func call(_ names: [String], _ body: (IMP, AnyClass, Selector) -> Void) {
        let cls: AnyClass = NSTouchBar.self
        for name in names {
            let sel = NSSelectorFromString(name)
            if let m = class_getClassMethod(cls, sel) { body(method_getImplementation(m), cls, sel); return }
        }
    }
}
