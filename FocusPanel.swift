import AppKit
import ApplicationServices

// MARK: - What the Focus menu's "Focus Panel…" item does
//
// It opens Control Centre on the Focus panel — every mode, the durations,
// Focus Settings. This is the job both reference apps settled on once their
// icons existed: Thaw's FocusExtra lists the modes in its own menu and toggles
// them, but that menu needs the DND service's answers, which only entitled
// apps get, or its database, which sits behind Full Disk Access; neither is on
// offer here. Dimble's Pelmet drives Control Centre's own panel through two
// Accessibility actions instead, which any trusted app may do, and that is the
// route taken here.
//
// The click that reaches this code is the menu item, not the icon itself: the
// icon's click opens MenuTidy's own menu first, because driving Control Centre
// straight from the icon flashed its base panel before the morph into the
// Focus module (measured: panel windows at 70 ms, Focus tile at 82 ms after
// the press — the flash is Control Centre's own open animation and cannot be
// shortened from outside). One explicit step keeps that flash on request.
//
// The Accessibility facts below were verified on this machine 2026-12-18
// (macOS 27) with a probe, not copied from either app's source:
//
// - The bar's Control Centre item is hosted by MenuBarAgent (NOT by
//   com.apple.controlcenter, whose process owns the panel's windows), and
//   carries AXIdentifier "com.apple.menuextra.controlcenter" with an AXPress
//   action. The press toggles the panel.
// - A Control Centre panel is an AXWindow of com.apple.controlcenter. The
//   Focus tile inside it carries AXIdentifier "module-FocusModes", and the
//   tile holds a checkbox whose actions are AXPress plus one custom action
//   named "Name:show details…" (the label is localised, so the whole name is
//   taken by its "Name:" prefix). The custom action swaps the panel to the
//   Focus module. AXPress on that checkbox is NOT it: a plain press toggles
//   Do Not Disturb.
// - No panel at all, or no Focus tile, falls back to opening Focus settings,
//   so a click never does nothing.
//
// Every click OPENS the panel; none of them "closes" it in bookkeeping.
// Dimble's Pelmet toggles, remembering whether it put the panel up, and the
// remembered state was the source of stuck clicks in the first cut of this
// file (2026-12-18): a flag outlived the panel it described and a click then
// did nothing at all. The stateless rule instead — a click on our item
// dismisses any panel Control Centre has up the way a click outside it does,
// so the open waits briefly for that dismissal to land, then presses the
// item — is deterministic: whatever the panel's state was, a click ends with
// the Focus module showing. Closing the panel is the user's move (click away
// or pick a mode), the same as any other Control Centre panel.
//
// Timing facts the flow is built around:
//
// - The dismissal of an open panel lands just before the click reaches us,
//   and the panel's tree is torn down while it lands. The open therefore
//   waits for the windows to empty before pressing the item, which is a
//   toggle: pressing mid-dismissal would fight the animation.
// - The panel takes a few frames to build and the tile appears with it, so
//   the tile is polled for after the press rather than read once.

/// Opens Control Centre's Focus panel from a click on the Focus proxy.
enum FocusPanel {

    /// An open is in flight, so a double-click cannot race two presses.
    private static var opening = false

    /// The Focus menu's "Focus Panel…" item. Idempotent against double-clicks.
    static func toggle() {
        guard !opening else { return }
        opening = true
        DispatchQueue.global(qos: .userInitiated).async {
            let opened = open()
            DispatchQueue.main.async {
                opening = false
                MTDebug.log(opened ? "focus panel: Focus module showing"
                                   : "focus panel: fallback ran (see lines above)")
            }
        }
    }

    /// The open, off the main thread. False when nothing usable came up and
    /// the settings fallback has run instead.
    private static func open() -> Bool {
        // A panel the click dismissed is still coming down.
        for _ in 0..<24 where !panels().isEmpty {
            Thread.sleep(forTimeInterval: 0.025)
        }
        guard let agent = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.MenuBarAgent").first,
              let item = find(in: AXUIElementCreateApplication(agent.processIdentifier),
                              depth: 8,
                              where: { attribute($0, kAXIdentifierAttribute) == "com.apple.menuextra.controlcenter" })
        else {
            MTDebug.log("focus panel: Control Centre item not found; opening Focus settings")
            openSettings()
            return false
        }
        guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
            // Not AX-trusted, most likely: the press lands nowhere.
            MTDebug.log("focus panel: press refused; opening Focus settings")
            openSettings()
            return false
        }
        // The panel takes a few frames to build; the tile appears with it.
        var sawPanelWithoutTile = false
        for _ in 0..<100 {
            Thread.sleep(forTimeInterval: 0.02)
            let windows = panels()
            if !windows.isEmpty { sawPanelWithoutTile = true }
            for panel in windows {
                if let tile = find(in: panel, depth: 8,
                                   where: { attribute($0, kAXIdentifierAttribute) == "module-FocusModes" }),
                   pressDetailsAction(on: tile) {
                    return true
                }
            }
        }
        // A panel came up without the Focus tile: it stays up for the user,
        // which is still something a click did. No panel at all is nothing.
        if sawPanelWithoutTile {
            MTDebug.log("focus panel: no Focus tile in the panel; leaving it up")
            return true
        }
        MTDebug.log("focus panel: never opened; opening Focus settings")
        openSettings()
        return false
    }

    /// The Focus tile's custom "show details" action, the one that swaps the
    /// panel to the Focus module. Its label is localised ("Details einblenden"
    /// and friends), so the custom action is taken by its "Name:" prefix —
    /// and never by AXPress, which toggles Do Not Disturb instead.
    private static func pressDetailsAction(on tile: AXUIElement) -> Bool {
        guard let box = find(in: tile, depth: 2,
                             where: { attribute($0, kAXRoleAttribute) == kAXCheckBoxRole })
        else { return false }
        var names: CFArray?
        AXUIElementCopyActionNames(box, &names)
        guard let details = ((names as? [String]) ?? []).first(where: { $0.hasPrefix("Name:") })
        else {
            MTDebug.log("focus panel: Focus tile has no details action")
            return true    // the panel is up; leave it to the user
        }
        return AXUIElementPerformAction(box, details as CFString) == .success
    }

    /// Focus settings, the fallback that makes the panel item always do
    /// something. Internal: the click menu's "Focus Settings…" is the same
    /// door.
    static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension")
        else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Accessibility plumbing

    /// Control Centre's windows, empty while none is up. Read whole, in case
    /// the panel is not the first window.
    private static func panels() -> [AXUIElement] {
        guard let controlCenter = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.controlcenter").first
        else { return [] }
        var value: AnyObject?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(controlCenter.processIdentifier),
                                      kAXWindowsAttribute as CFString, &value)
        return (value as? [AXUIElement]) ?? []
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func find(in element: AXUIElement, depth: Int,
                             where matches: (AXUIElement) -> Bool) -> AXUIElement? {
        if matches(element) { return element }
        guard depth > 0 else { return nil }
        var children: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
              let kids = children as? [AXUIElement] else { return nil }
        for kid in kids {
            if let hit = find(in: kid, depth: depth - 1, where: matches) { return hit }
        }
        return nil
    }
}