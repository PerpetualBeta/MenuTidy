import SwiftUI
import ApplicationServices

/// App-specific settings sections shown inside JorvikSettingsView:
///  - Auto-Collapse (enable + delay)
///  - The app-control permission (JorvikKit's standard section; the caption
///    below says what it is for on this Mac)
///  - Menu Bar Icon (JorvikKit's standard pill settings)
///
/// Accessibility is needed for two different reasons depending on the OS, and
/// the row explains whichever one applies:
///
/// - macOS 14-26: by Reveal Hidden Icons, to enumerate other apps' status items
///   via the AX API. Without it the reveal panel comes up empty, but collapsing
///   still works, because the spacer needs no permission.
/// - macOS 27 and later: to work out which icons sit left of the chevron, which
///   is what the collapse allow-list is built from. **Without it MenuTidy cannot
///   collapse at all** — it refuses rather than hide every icon on the Mac.
///   That makes it a hard requirement on 27, not an optional extra.
///
/// Launch at Login and Updates sections are provided by JorvikSettingsView
/// itself, so they don't need to appear here.
struct MenuTidySettingsContent: View {
    var onPillChanged: () -> Void
    var onAutoCollapseChanged: () -> Void

    var body: some View {
        MenuTidyAutoCollapseSettings(onChanged: onAutoCollapseChanged)

        AccessibilityPermissionSettings(
            appName: "MenuTidy",
            purpose: "works out which icons sit left of the collapse chevron, so it needs the full grant; without it MenuTidy cannot collapse at all.",
            caption: MenuBarRestriction.isAvailable
                ? "Required: this is how MenuTidy works out which icons sit left of the chevron; collapsing does nothing without it."
                : "Needed only by Reveal Hidden Icons. Collapsing works without it."
        )

        MenuBarPillSettings(onChanged: onPillChanged)
    }
}

/// Settings section for auto-collapse — promoted from a hidden `defaults write`
/// flag to a first-class setting. Backs the `autoCollapse` (Bool) and
/// `autoCollapseDelay` (whole seconds) UserDefaults keys; the app re-reads them
/// live via `onChanged` so changes apply without a relaunch.
struct MenuTidyAutoCollapseSettings: View {
    static let maxSeconds = 999

    @State private var enabled = UserDefaults.standard.bool(forKey: "autoCollapse")
    @State private var seconds = MenuTidyAutoCollapseSettings.loadSeconds()
    var onChanged: (() -> Void)?

    /// Absent key → 2 s default; present → clamped to 0…max. 0 is valid and
    /// means "collapse the moment the pointer leaves the menu bar".
    static func loadSeconds() -> Int {
        let d = UserDefaults.standard
        let raw = d.object(forKey: "autoCollapseDelay") == nil ? 2 : d.integer(forKey: "autoCollapseDelay")
        return min(maxSeconds, max(0, raw))
    }

    var body: some View {
        Section("Auto-Collapse") {
            Toggle("Automatically collapse the menu bar", isOn: $enabled)
                .onChange(of: enabled) { _, newValue in
                    UserDefaults.standard.set(newValue, forKey: "autoCollapse")
                    onChanged?()
                }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Collapse after")
                    Spacer()
                    TextField("", value: $seconds, format: .number)
                        .labelsHidden()
                        .frame(width: 54)
                        .multilineTextAlignment(.trailing)
                    Stepper("", value: $seconds, in: 0...Self.maxSeconds)
                        .labelsHidden()
                    Text(seconds == 1 ? "second" : "seconds")
                        .foregroundStyle(.secondary)
                }
                .disabled(!enabled)
                .onChange(of: seconds) { _, newValue in
                    // TextField can produce out-of-range values; the Stepper can't.
                    let clamped = min(Self.maxSeconds, max(0, newValue))
                    if clamped != newValue { seconds = clamped; return }  // re-fires with clamped
                    UserDefaults.standard.set(clamped, forKey: "autoCollapseDelay")
                    onChanged?()
                }
                Text("Tidies the menu bar this many seconds after the pointer leaves it. Set to 0 to collapse the moment you move away.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
