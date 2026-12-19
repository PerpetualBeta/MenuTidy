import AppKit
import CoreGraphics

/// Closes the menu-bar tooltips a collapse would orphan.
///
/// ## Why this exists
///
/// A status item's tooltip is a window owned by the app that owns the item,
/// at the tooltip window layer. When the bar collapses, the item's owner is
/// never told, and on macOS 27 the tooltip's fade never fires: the tooltip
/// stays on screen indefinitely. The same stuck-tooltip fault Apple tracks in
/// FB25538547; a collapse makes it permanent for the hidden item. So collapse
/// closes them first.
///
/// ## What was measured
///
/// On 2026-12-19, against a live tooltip on this Mac: tooltip windows sit at
/// layer 103 (ten of them in the window list, every one a tooltip, some of
/// them stuck from earlier collapses). Posting ONE mouse-moved event straight
/// to the owner process, at a point away from every menu bar, makes the
/// owner's tooltip manager fade the tooltip. The physical cursor does not
/// move: `CGEventPostToPid` delivers to the process without touching the
/// window-server cursor. Nothing else was needed — no keys, no clicks, no
/// private API.
///
/// ## Fail-soft
///
/// The layer number is measured, not public. If Apple ever moves tooltips to
/// another layer the sweep finds nothing and does nothing, which leaves the
/// fault exactly as it is today — no worse than not having the sweep.
enum TooltipSweep {

    /// The window layer macOS gives tooltip windows. Measured 103 on macOS
    /// 27.x on 2026-12-19.
    static let tooltipLayer = 103

    /// How far below a display's top edge a tooltip window can sit and still
    /// belong to a menu-bar item: the bar is 30 pt, a tooltip shows about
    /// 20 pt below the pointer, and a multi-line body adds a little more.
    /// Measured live tooltips sat at y = 40 and stuck ones at y = 35..53.
    static let stripDepth: Double = 90

    /// Close every open menu-bar tooltip, including this app's own.
    ///
    /// One synthetic mouse-moved per owner process, posted per-process so the
    /// user's cursor never jumps. Safe to call when nothing is open: the
    /// window list comes back empty and this returns without posting.
    static func closeOpenMenuBarTooltips() {
        // CG y of each display's top edge, and the strip below it. CGWindow
        // bounds are in CG coordinates (top-left origin, union of displays at
        // 0,0), while NSScreen is bottom-left origin, hence the flip. The
        // union's height is the greatest maxY, not the tallest screen: a
        // display arranged above the primary pushes the primary's strip down.
        let unionHeight = NSScreen.screens.map(\.frame.maxY).max() ?? 0
        var strips: [(lower: Double, upper: Double)] = []
        for screen in NSScreen.screens {
            let top = unionHeight - screen.frame.maxY
            strips.append((top, top + stripDepth))
        }

        var owners = Set<pid_t>()
        let onScreen = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
        for window in onScreen as? [[String: Any]] ?? [] {
            guard let layer = window["kCGWindowLayer"] as? Int, layer == tooltipLayer,
                  let ownerPID = window["kCGWindowOwnerPID"] as? Int,
                  let bounds = window["kCGWindowBounds"] as? [String: Any],
                  let minY = bounds["Y"] as? Double else { continue }
            if strips.contains(where: { minY >= $0.lower && minY < $0.upper }) {
                owners.insert(pid_t(ownerPID))
            }
        }
        guard !owners.isEmpty else { return }

        // A point far from every menu bar: 60 pt above the main display's
        // bottom edge. It only has to be outside the owner's anchor view, not
        // meaningful.
        let main = NSScreen.main
        let far = CGPoint(x: main?.frame.midX ?? 500,
                          y: unionHeight - (main?.frame.minY ?? 0) - 60)
        for owner in owners {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                    mouseCursorPosition: far, mouseButton: .left)?.postToPid(owner)
        }
        MTDebug.log("tooltip sweep: posted \(owners.count) mouse-move(s) to close open menu-bar tooltips")
    }
}