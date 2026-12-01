import AppKit
import Darwin
import ObjectiveC.runtime

enum PrivateTouchBar {
    private static let framework = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    private typealias Presence = @convention(c) (CFString, Bool) -> Void
    private typealias CloseBox = @convention(c) (Bool) -> Void
    private typealias TrayAction = @convention(c) (AnyClass, Selector, NSTouchBarItem) -> Void
    private typealias Present = @convention(c) (AnyClass, Selector, NSTouchBar, NSString) -> Void
    private typealias Minimize = @convention(c) (AnyClass, Selector, NSTouchBar) -> Void

    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
        guard let framework else { return nil }
        return dlsym(framework, name)
    }

    private static func method(_ owner: AnyClass, _ name: String, objects: UInt32) -> (Selector, IMP)? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getClassMethod(owner, selector),
              method_getNumberOfArguments(method) == objects + 2
        else { return nil }
        var buffer = [CChar](repeating: 0, count: 64)
        method_getReturnType(method, &buffer, buffer.count)
        guard buffer[0] == 118 else { return nil } // Objective-C encoding for void.
        for index in 2..<(objects + 2) {
            method_getArgumentType(method, index, &buffer, buffer.count)
            guard buffer[0] == 64 else { return nil } // Objective-C object argument.
        }
        return (selector, method_getImplementation(method))
    }

    // NSTouchBar.isVisible only reports eligibility, including on some Macs without a display.
    static var displayIsAvailable: Bool? {
        guard let status = symbol("DFRGetStatus") else { return nil }
        typealias GetStatus = @convention(c) () -> UInt32
        return unsafeBitCast(status, to: GetStatus.self)() != 0
    }

    static func install(_ item: NSTouchBarItem) -> Bool {
        guard let presence = symbol("DFRElementSetControlStripPresenceForIdentifier"),
              let (add, addImp) = method(NSTouchBarItem.self, "addSystemTrayItem:", objects: 1),
              method(NSTouchBar.self, "presentSystemModalTouchBar:systemTrayItemIdentifier:", objects: 2) != nil,
              method(NSTouchBar.self, "minimizeSystemModalTouchBar:", objects: 1) != nil
        else { return false }
        unsafeBitCast(addImp, to: TrayAction.self)(NSTouchBarItem.self, add, item)
        unsafeBitCast(presence, to: Presence.self)(item.identifier.rawValue as CFString, true)
        return true
    }

    static func present(_ bar: NSTouchBar, tray: NSTouchBarItem.Identifier) -> Bool {
        guard let (selector, imp) = method(NSTouchBar.self, "presentSystemModalTouchBar:systemTrayItemIdentifier:", objects: 2)
        else { return false }
        if let close = symbol("DFRSystemModalShowsCloseBoxWhenFrontMost") {
            unsafeBitCast(close, to: CloseBox.self)(true)
        }
        unsafeBitCast(imp, to: Present.self)(NSTouchBar.self, selector, bar, tray.rawValue as NSString)
        return true
    }

    static func minimize(_ bar: NSTouchBar) {
        guard let (selector, imp) = method(NSTouchBar.self, "minimizeSystemModalTouchBar:", objects: 1) else { return }
        unsafeBitCast(imp, to: Minimize.self)(NSTouchBar.self, selector, bar)
    }

    static func uninstall(_ item: NSTouchBarItem) {
        if let presence = symbol("DFRElementSetControlStripPresenceForIdentifier") {
            unsafeBitCast(presence, to: Presence.self)(item.identifier.rawValue as CFString, false)
        }
        if let (remove, imp) = method(NSTouchBarItem.self, "removeSystemTrayItem:", objects: 1) {
            unsafeBitCast(imp, to: TrayAction.self)(NSTouchBarItem.self, remove, item)
        }
    }
}
