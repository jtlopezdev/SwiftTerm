#if os(macOS) && !SWIFTTERM_EMBEDDED
import AppKit

extension TerminalView {
    /// Changes the host defaults under the same lock used to parse OSC 10/11.
    /// An active program override remains visible until OSC 110/111 restores
    /// the latest host color.
    public func setHostDefaultColors(foreground: NSColor, background: NSColor) {
        withTerminal { terminal in
            if let slot = terminal.cold.foregroundOverride, slot.osc == terminal.foregroundColor {
                terminal.cold.foregroundOverride = (foreground.getTerminalColor(), slot.osc)
            } else {
                terminal.cold.foregroundOverride = nil
                setNativeForegroundColorLocked(foreground)
            }
            if let slot = terminal.cold.backgroundOverride, slot.osc == terminal.backgroundColor {
                terminal.cold.backgroundOverride = (background.getTerminalColor(), slot.osc)
            } else {
                terminal.cold.backgroundOverride = nil
                setNativeBackgroundColorLocked(background)
            }
        }
    }
}
#endif
