import AgentTermKit
import AppKit
import Carbon.HIToolbox

extension Key {
    /// The keys that are no character.
    init?(_ event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape: self = .escape
        case kVK_Tab: self = .tab
        case kVK_Return, kVK_ANSI_KeypadEnter: self = .enter
        case kVK_Delete: self = .backspace
        case kVK_ForwardDelete: self = .delete
        case kVK_UpArrow: self = .up
        case kVK_DownArrow: self = .down
        case kVK_LeftArrow: self = .left
        case kVK_RightArrow: self = .right
        case kVK_Home: self = .home
        case kVK_End: self = .end
        case kVK_PageUp: self = .pageUp
        case kVK_PageDown: self = .pageDown
        case kVK_Help: self = .insert
        case kVK_F1: self = .f1
        case kVK_F2: self = .f2
        case kVK_F3: self = .f3
        case kVK_F4: self = .f4
        case kVK_F5: self = .f5
        case kVK_F6: self = .f6
        case kVK_F7: self = .f7
        case kVK_F8: self = .f8
        case kVK_F9: self = .f9
        case kVK_F10: self = .f10
        case kVK_F11: self = .f11
        case kVK_F12: self = .f12
        default: return nil
        }
    }
}

extension Modifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.option) { insert(.alt) }
    }
}
