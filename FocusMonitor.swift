import AppKit

// MARK: - Focus state from the unified log
//
// Håvard asked (MenuTidy issue #5) whether MenuTidy could draw its own Focus
// icon, because macOS 27 takes the system's away while the bar is collapsed.
// The September reply to that issue proved the icon cannot be *kept*: the
// Focus item leaves the Accessibility tree entirely while collapsed, and
// `INFocusStatusCenter` reports only the shared Focus status, which reads
// "not focused" through real toggles. Jonathan added the other half on
// 2026-12-18: expanded, the system's indicator does not return either, so
// MenuTidy's icon is the indicator at all times, not just while collapsed.
// What the September reply could not rule out was *discovering* the state by
// another route, and two open-source menu bar apps (Thaw's ThawExtras,
// Dimble's Pelmet) have shown one that works for unentitled apps:
// donotdisturbd narrates every Focus transition to the unified log with the
// mode's name and SF Symbol in clear, and any process may read the log.
//
// Verified on this machine 2026-12-18: `log show` with the predicate below
// returns real transitions, and the state-update line carries e.g.
// `name: Jon Hollin; modeIdentifier: com.apple.donotdisturb.mode.figurestand;
// symbolImageName: figure.stand`. No permission of any kind is involved —
// reading the log is not a TCC service — which matters for an app whose
// permission story is already heavy.
//
// The parse rules below were derived from the shape of those real lines and
// from the message formats themselves; no source of either reference app was
// copied. Facts they established that this file relies on:
//
// - os_log cuts the whole line at about 1 KB, and the message repeats the
//   PREVIOUS state after the current one. So the fields are read from the
//   first `mode: <DNDMode` block, which comes early, and everything after
//   `previousState:` is thrown away.
// - A state update with no Focus on says `activeModeConfiguration: (null)`.
// - The snapshot line's `activeAssertionUUIDs` list is recomputed on every
//   change, including changes never announced with a state update (a Focus
//   that ends on another device while the Mac sleeps surfaces at wake as an
//   empty list and nothing else). An empty list therefore says "off" even
//   when the newest state update said otherwise.
// - A boot into a Focus that was already on writes no state update at all,
//   only snapshots holding its assertion. The first state update may come
//   much later, when a schedule rolls over. That is why the boot read weighs
//   the two line kinds instead of only reading the newest one.

/// The lines of donotdisturbd's Focus narration, parsed.
///
/// Pure string work, so the shape of a real line can be pinned in a test and
/// so nothing here touches a process or a thread.
enum FocusLog {

    /// One Focus mode as macOS describes it. Both fields are as logged; a
    /// symbol the system keeps private (Work's `person.lanyardcard.fill` is
    /// one) simply fails to resolve at draw time and the caller falls back.
    struct Mode: Equatable {
        let name: String
        let symbolName: String
    }

    /// What a window of the log says was on. See `FocusMonitor.recoverBootState`
    /// for how the three cases are weighed across windows.
    enum BootRead: Equatable {
        /// The lines decided it: a mode, or nil for no Focus on.
        case settled(Mode?)
        /// A Focus is on and the window never named it. Widen the window.
        case unnamed
        /// Not a line on record.
        case nothing
    }

    /// The two message shapes that carry state, restricted to donotdisturbd.
    ///
    /// The subsystem clause is belt-and-braces: `process ==` already pins it.
    /// It earns its place by making this app's `log stream` children
    /// identifiable in `pgrep` output by a string no other menu bar app's
    /// predicate contains (see `FocusMonitor.reapOrphanedStreams`).
    static let predicate = """
        process == "donotdisturbd" AND subsystem == "com.apple.donotdisturb" \
        AND ((category == "ServiceProvider" AND eventMessage BEGINSWITH "Did receive state update") \
        OR (category == "StateProvider" AND eventMessage BEGINSWITH "Calculate DND state for snapshot"))
        """

    /// A marker substring of `predicate`, unique to this app's streams.
    static let orphanMarker = "com.apple.donotdisturb"

    /// The prefix of the line that announces a transition, current state first.
    static let stateUpdatePrefix = "Did receive state update"

    /// The prefix of the line that recomputes the assertion list.
    static let snapshotPrefix = "Calculate DND state for snapshot"

    /// What to draw when a mode's symbol does not resolve, or the log named
    /// no mode. Apple's own indicator is a crescent, so the proxy is too.
    static let fallbackSymbolName = "moon.fill"

    // MARK: Classification

    static func isStateUpdate(_ message: String) -> Bool {
        message.hasPrefix(stateUpdatePrefix)
    }

    static func isSnapshot(_ message: String) -> Bool {
        message.hasPrefix(snapshotPrefix)
    }

    /// Whether a snapshot line says no Focus is on: an empty
    /// `activeAssertionUUIDs` list. The list is written across lines, so the
    /// test is "everything between the parentheses is whitespace".
    static func snapshotSaysOff(_ message: String) -> Bool {
        guard isSnapshot(message),
              let open = message.range(of: "activeAssertionUUIDs=("),
              let close = message[open.upperBound...].firstIndex(of: ")")
        else { return false }
        return message[open.upperBound..<close].allSatisfy(\.isWhitespace)
    }

    /// A snapshot line that still names an assertion: a Focus is on, but this
    /// line does not say which. Decisive only in aggregate; see `bootRead`.
    static func holdsAssertion(_ message: String) -> Bool {
        isSnapshot(message) && !snapshotSaysOff(message)
    }

    /// A line whose presence alone settles the state: any state update (which
    /// names the mode, or says there is none), and a snapshot that says off.
    static func isDecisive(_ message: String) -> Bool {
        !isSnapshot(message) || snapshotSaysOff(message)
    }

    // MARK: Parsing

    /// The mode a state-update message says is active now, or nil when it says
    /// none is. Only the current-state half is read (see the note at the top
    /// of this file), and within it the fields come from the first mode block.
    static func mode(in message: String) -> Mode? {
        guard isStateUpdate(message) else { return nil }
        var current = Substring(message)
        if let previous = current.range(of: "previousState:") {
            current = current[..<previous.lowerBound]
        }
        guard !current.contains("activeModeConfiguration: (null)"),
              let blockStart = current.range(of: "mode: <DNDMode")
        else { return nil }
        let block = current[blockStart.upperBound...]
        guard let identifier = value(after: "modeIdentifier", in: block) else { return nil }
        return Mode(
            name: value(after: "name", in: block) ?? identifier,
            symbolName: value(after: "symbolImageName", in: block) ?? fallbackSymbolName
        )
    }

    /// A `key: value` field of the `<DNDMode …>` description style: the value
    /// runs to the field separator or the object's closing bracket.
    private static func value(after key: String, in text: Substring) -> String? {
        guard let range = text.range(of: " \(key): ") else { return nil }
        let rest = text[range.upperBound...]
        let end = rest.firstIndex(where: { $0 == ";" || $0 == ">" }) ?? rest.endIndex
        let value = rest[..<end].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    // MARK: Boot read

    /// What a window of the log says was on, from the window's messages in the
    /// order `log show` hands them out (oldest first).
    ///
    /// The newest decisive line normally decides. It cannot decide alone: a
    /// boot into a Focus that was already on writes no state update, only
    /// snapshots holding its assertion, and the update may come much later
    /// when a schedule rolls over. So a held snapshot NEWER than the newest
    /// decisive line means a Focus is on whatever that line said, and the mode
    /// is taken from the newest state update at or before the snapshot.
    static func bootRead(_ messages: [String]) -> BootRead {
        let lastDecisive = messages.lastIndex(where: isDecisive)
        let lastHeld = messages.lastIndex(where: holdsAssertion)
        if let lastHeld, lastDecisive.map({ lastHeld > $0 }) ?? true {
            guard let mode = messages[...lastHeld].reversed().lazy
                    .compactMap(mode(in:)).first
            else { return .unnamed }
            return .settled(mode)
        }
        guard let lastDecisive else { return .nothing }
        return .settled(mode(in: messages[lastDecisive]))
    }
}

// MARK: - The monitor

/// Watches Focus and reports state changes, through a `log stream` child that
/// follows donotdisturbd's narration.
///
/// Lives in the app process, never in the holder: the holder deliberately
/// creates no `NSApplication` and does no work beyond holding the assertion.
///
/// Everything on this path fails soft. A machine where `log stream` is
/// refused (some managed setups answer "Must be admin") simply never leaves
/// the initial `.off` state, and the retry backs off rather than spinning.
final class FocusMonitor {

    /// What Focus is doing, as far as this app knows.
    enum State: Equatable {
        case off
        /// A Focus is on. `nil` fields mean the log said "on" without ever
        /// naming the mode (see `FocusLog.holdsAssertion`).
        case on(name: String?, symbolName: String?)
    }

    private(set) var state: State = .off {
        didSet {
            guard state != oldValue else { return }
            MTDebug.log("focus: \(Self.describe(state))")
            onChange?(state)
        }
    }

    /// Fires on the main thread whenever `state` changes.
    var onChange: ((State) -> Void)?

    // MARK: Tuning knobs

    /// The gap before the first reopen after a stream ends.
    private static let initialRetryDelay: TimeInterval = 2
    /// The ceiling on the gap. A stream that stays up for a minute resets the
    /// wait, so a machine where streams die slowly retries slowly and one
    /// where they die at once does not hammer.
    private static let maximumRetryDelay: TimeInterval = 60
    /// How long a stream must have stayed up for its end to look like a
    /// logd restart or a sleep rather than a refusal, resetting the wait.
    private static let uptimeThatResetsTheWait: TimeInterval = 60

    // MARK: State

    private var stream: Process?
    private var streamOpenedAt: Date?
    private var stopped = true
    private var retryDelay = FocusMonitor.initialRetryDelay
    /// Transitions the live stream has applied. The boot read yields to them:
    /// a replay that finishes after a transition it cannot see is stale.
    private var transitionsSeen = 0
    private var terminationObserver: NSObjectProtocol?

    // MARK: Lifecycle

    /// Begin watching. Idempotent; safe to call on every settings change.
    func start() {
        guard stopped else { return }
        stopped = false
        installTerminationObserver()
        reapOrphanedStreams()
        recoverBootState(seenTransitions: transitionsSeen)
        openStream()
    }

    /// Stop watching and take the child with it. A `Process` outlives its
    /// parent, and a `log stream` left behind would keep running for as long
    /// as logd keeps writing into a pipe nobody reads.
    func stop() {
        stopped = true
        (stream?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        stream?.terminate()
        stream = nil
        streamOpenedAt = nil
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
            self.terminationObserver = nil
        }
    }

    private func installTerminationObserver() {
        guard terminationObserver == nil else { return }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.stop() }
    }

    // MARK: Boot

    /// What was on when the app started. Runs off the main thread: a `log
    /// show` replay is a process launch and a scan, and the largest windows
    /// take seconds.
    ///
    /// The windows escalate. An hour covers a mode switched moments before a
    /// relaunch; a day catches the ones that outlive it. A boot into a Focus
    /// that was already on writes no state update at all, so only a longer
    /// replay can name it — but a week's replay costs more than it can find,
    /// so it is the last resort, not the first.
    private func recoverBootState(seenTransitions: Int) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            var read = FocusLog.BootRead.nothing
            for window in Self.bootReadWindows {
                let messages = Self.logMessages(["show", "--last", window,
                                                 "--style", "ndjson",
                                                 "--predicate", FocusLog.predicate])
                read = FocusLog.bootRead(messages)
                switch read {
                case .settled:
                    break
                case .unnamed:
                    continue    // on, and this window never named it: read wider
                case .nothing where window != Self.bootReadWindows.first:
                    break       // a week found nothing; stop paying for more
                case .nothing:
                    continue
                }
                break
            }
            DispatchQueue.main.async {
                // A transition the stream caught while the replay ran is newer.
                guard !self.stopped, self.transitionsSeen == seenTransitions else { return }
                switch read {
                case .settled(let mode):
                    self.state = mode.map { .on(name: $0.name, symbolName: $0.symbolName) } ?? .off
                case .unnamed:
                    self.state = .on(name: nil, symbolName: nil)
                case .nothing:
                    break   // no Focus on record; stay off
                }
            }
        }
    }

    /// The replay windows, cheapest first.
    private static let bootReadWindows = ["1h", "24h", "7d"]

    // MARK: Live

    private func openStream() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["stream", "--style", "ndjson",
                             "--predicate", FocusLog.predicate]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        let lines = LineSplitter()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            for line in lines.split(appending: chunk) {
                guard let message = Self.eventMessage(in: line) else { continue }
                // Held snapshots (on, unnamed) are deliberate: the boot read
                // weighs them, the live stream does not. A state update either
                // names the mode or says there is none, and an empty assertion
                // list says off even after an update claimed otherwise.
                let next: State?
                if FocusLog.isStateUpdate(message) {
                    let mode = FocusLog.mode(in: message)
                    next = mode.map { .on(name: $0.name, symbolName: $0.symbolName) } ?? .off
                } else if FocusLog.snapshotSaysOff(message) {
                    next = .off
                } else {
                    next = nil
                }
                guard let next else { continue }
                DispatchQueue.main.async {
                    guard let self, !self.stopped else { return }
                    self.transitionsSeen += 1
                    self.state = next
                }
            }
        }
        process.terminationHandler = { [weak self] _ in self?.streamEnded() }
        do {
            try process.run()
            stream = process
            streamOpenedAt = Date()
            retryDelay = FocusMonitor.initialRetryDelay
            MTDebug.log("focus: log stream open (pid \(process.processIdentifier))")
        } catch {
            MTDebug.log("focus: log stream failed to start: \(error.localizedDescription)")
            scheduleReopen(after: FocusMonitor.maximumRetryDelay)
        }
    }

    /// logd restarts, sleeps and kills end the child. Come back with a wait
    /// that grows while the ends keep coming quickly, and that a stream which
    /// stayed up resets.
    private func streamEnded() {
        stream = nil
        guard !stopped else { return }
        let uptime = streamOpenedAt.map { Date().timeIntervalSince($0) } ?? 0
        streamOpenedAt = nil
        if uptime >= FocusMonitor.uptimeThatResetsTheWait {
            retryDelay = FocusMonitor.initialRetryDelay
        } else {
            retryDelay = min(FocusMonitor.maximumRetryDelay, retryDelay * 2)
        }
        MTDebug.log("focus: log stream ended after \(Int(uptime))s; reopening in \(Int(retryDelay))s")
        scheduleReopen(after: retryDelay)
    }

    private func scheduleReopen(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped, self.stream == nil else { return }
            // The gap may have hidden a transition. Weigh the log again.
            self.recoverBootState(seenTransitions: self.transitionsSeen)
            self.openStream()
        }
    }

    /// Kill any `log stream` this app left behind. A crash strands the child
    /// under launchd, and any stream running our predicate is ours — the
    /// marker is a string no other menu bar app's predicate contains.
    private func reapOrphanedStreams() {
        DispatchQueue.global(qos: .utility).async {
            let pids = Self.runProcess("/usr/bin/pgrep",
                                       ["-P", "1", "-f", FocusLog.orphanMarker])
                .components(separatedBy: "\n")
                .compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
            for pid in pids where pid != getpid() { kill(pid, SIGTERM) }
            if !pids.isEmpty {
                MTDebug.log("focus: reaped \(pids.count) orphaned log stream(s)")
            }
        }
    }

    // MARK: log plumbing

    /// Run `log` with `arguments` and hand back the `eventMessage` of every
    /// line, in order. Off the main thread only; callers wrap it.
    ///
    /// The header line a stream prints first, the count `log show` appends,
    /// and another logged-in user's lines are dropped: donotdisturbd runs
    /// once per user, and only this user's Focus is this app's business.
    private static func logMessages(_ arguments: [String]) -> [String] {
        runProcess("/usr/bin/log", arguments)
            .components(separatedBy: "\n")
            .compactMap(eventMessage(in:))
    }

    /// The `eventMessage` of one ndjson line, or nil for anything that is not
    /// this user's log event.
    static func eventMessage(in line: String) -> String? {
        guard line.hasPrefix("{"),
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              (object["userID"] as? Int).map({ $0 == Int(getuid()) }) ?? true
        else { return nil }
        return object["eventMessage"] as? String
    }

    /// A process to completion on a pipe, its output as text. Empty on any
    /// failure; the failure itself is only worth a debug line, and the
    /// callers all fail soft anyway.
    private static func runProcess(_ executable: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.qualityOfService = .utility
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            MTDebug.log("focus: \(executable) failed: \(error.localizedDescription)")
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Reassembles a pipe's chunks into lines. The readability handler runs
    /// serially on the handle's own queue, so no locking is needed.
    private final class LineSplitter {
        private var pending = Data()

        func split(appending chunk: Data) -> [String] {
            pending.append(chunk)
            var lines: [String] = []
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = String(data: pending[..<newline], encoding: .utf8)
                pending.removeSubrange(...newline)
                if let line { lines.append(line) }
            }
            return lines
        }
    }

    // MARK: Description

    private static func describe(_ state: State) -> String {
        switch state {
        case .off: return "off"
        case .on(let name, let symbol):
            guard let name else { return "on (unnamed)" }
            return "on — \(name)\(symbol.map { " (\($0))" } ?? "")"
        }
    }
}