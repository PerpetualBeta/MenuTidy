import SwiftUI

/// The app-control permission settings section, shared across the estate.
///
/// Renders the row the way each macOS names the permission (Accessibility,
/// Device Control and Data Access, System & App Protection Override — see
/// `JorvikPermissionWatcher.accessibilityPaneTitle`), with three states on
/// macOS 27.3 and later:
///
/// - **Granted** — the full grant; the app works.
/// - **Limited** — a Choose-Apps grant. It passes the plain trust check, but
///   every AX read fails and keystroke taps are silently dropped, so it must
///   never render as "Granted". Field evidence: DGR Labs and VoiceInk, plus
///   our own `kAXErrorAPIDisabled` (-25211) measurement on 26C62.
/// - **Not granted** — the Grant Access button.
///
/// On macOS 27.3+ the system prompt is gone: `promptForAccessibility()` only
/// registers the app as a requester (it then appears under **Recently
/// Requested** in the pane's + menu). The Grant button therefore opens an
/// explainer of the new flow, because the flow itself is the hard part: press
/// +, find the app, and choose **Override System Protections** — the
/// "safer-looking" Choose Apps option grants nothing usable.
///
/// Every app supplies its own `purpose` sentence. That sentence is the whole
/// point of the sheet: it tells the user what their Mac is being asked to
/// surrender, in this app's terms.
public struct AccessibilityPermissionSettings: View {
    @StateObject private var accessibility = JorvikPermissionWatcher.accessibility()
    @State private var showingExplainer = false

    /// The app's display name, for the explainer sheet.
    public let appName: String
    /// One sentence, in this app's terms, of what the permission lets the app
    /// do. First line of the macOS 27.3 explainer sheet. Example: "reads the
    /// menu bar to draw the Apple logo and track menus, so it needs the full
    /// grant."
    public let purpose: String
    /// Row label. Most apps say "Accessibility"; RainbowApple says
    /// "Menu-bar control" because it names what the grant does.
    public var rowLabel: String = "Accessibility"
    /// Optional caption under the row, shown on every macOS version.
    public var caption: String?
    /// Optional caption shown under a Limited grant. The default states the
    /// fix; apps can say what specifically fails without it.
    public var limitedCaption: String?

    public init(appName: String,
                purpose: String,
                rowLabel: String = "Accessibility",
                caption: String? = nil,
                limitedCaption: String? = nil) {
        self.appName = appName
        self.purpose = purpose
        self.rowLabel = rowLabel
        self.caption = caption
        self.limitedCaption = limitedCaption
    }

    public var body: some View {
        Section(JorvikPermissionWatcher.accessibilityPaneTitle) {
            HStack {
                Text(rowLabel)
                Spacer()
                statusView
            }
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if accessibility.isLimited {
                Text(limitedCaption ?? "Chosen apps only. The full grant is required: remove this entry and grant Override System Protections.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showingExplainer) {
            explainerSheet
        }
    }

    @ViewBuilder
    private var statusView: some View {
        if accessibility.isGranted && !accessibility.isLimited {
            Label("Granted", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.caption)
        } else if accessibility.isLimited {
            Label("Limited", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
            Button("Fix…") { request() }
                .font(.caption)
        } else {
            Button("Grant Access") { request() }
                .font(.caption)
        }
    }

    private func request() {
        // Below macOS 27.3 this shows the system prompt. On 27.3+ it registers
        // the app as a requester, silently; the explainer is the user-facing
        // half of the ask.
        JorvikPermissionWatcher.promptForAccessibility()
        if JorvikPermissionWatcher.usesProtectionOverride {
            showingExplainer = true
        }
    }

    private var explainerSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Granting full control")
                .font(.headline)
            Text("macOS 27.3 changed this permission. \(appName) \(purpose)")
            Text("In System Settings:")
            VStack(alignment: .leading, spacing: 8) {
                stepRow(1, "Press + and choose \(appName) under Recently Requested. If it is not listed yet, wait a few seconds and press + again.")
                stepRow(2, "Choose Override System Protections. Choose Apps looks safer but does not work for this kind of app: reads fail and keystroke taps are silently dropped.")
                stepRow(3, "Confirm the warnings and enter your password.")
            }
            .font(.callout)
            HStack {
                Button("Open System Settings") {
                    JorvikPermissionWatcher.openSettings(pane: .accessibility)
                }
                Spacer()
                Button("Close") { showingExplainer = false }
            }
        }
        .padding()
        .frame(width: 440)
    }

    // Label ellipsises long text in a constrained sheet instead of wrapping, so
    // the rows are built by hand: icon and text side by side, text free to grow.
    private func stepRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "\(number).circle")
                .foregroundStyle(.secondary)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}