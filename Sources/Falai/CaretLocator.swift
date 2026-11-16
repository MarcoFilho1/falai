import AppKit
import ApplicationServices

enum CaretLocator {
    /// Retângulo do cursor de texto na janela em foco, em coordenadas do AppKit (origem embaixo).
    static func caretRect() -> CGRect? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement

        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
              let range else { return nil }

        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, range, &bounds) == .success,
              let bounds, CFGetTypeID(bounds) == AXValueGetTypeID() else { return nil }

        var rect = CGRect.zero
        guard AXValueGetValue(bounds as! AXValue, .cgRect, &rect) else { return nil }

        // AX usa origem no topo da tela principal; AppKit usa embaixo.
        guard let screenHeight = NSScreen.screens.first?.frame.height else { return nil }
        rect.origin.y = screenHeight - rect.origin.y - rect.height
        return rect
    }
}
