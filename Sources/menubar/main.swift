// ClaudeUsage — menu bar readout of remaining Claude subscription usage.
//
// Reads ~/.claude/usage-menubar/usage.json, written by claude-usage-tap running
// as Claude Code's statusLine hook. The tap only fires while a Claude Code
// session is open, so this app treats its data as a last-known reading and says
// so plainly once it goes stale rather than showing a confident stale number.

import AppKit

// MARK: - Model

struct Window {
    let usedPercentage: Double
    let resetsAt: Date?
    /// Percentage points of this window's limit, per model, largest first.
    let attribution: [(model: String, points: Double)]

    var remainingPercentage: Double { max(0, min(100, 100 - usedPercentage)) }

    /// Consumed points no model can be credited with: spend from before
    /// tracking began, from other clients, or from between renders.
    var untrackedPoints: Double {
        max(0, usedPercentage - attribution.reduce(0) { $0 + $1.points })
    }
}

struct Reading {
    var fiveHour: Window?
    var sevenDay: Window?
    var contextRemainingPercentage: Double?
    var contextWindowSize: Double?
    var model: String?
    var rateObservedAt: Date?

    var isEmpty: Bool { fiveHour == nil && sevenDay == nil }
}

enum DisplayMode: String, CaseIterable {
    case lowest, fiveHour, sevenDay

    var label: String {
        switch self {
        case .lowest: return "Whichever is lower"
        case .fiveHour: return "5-hour window"
        case .sevenDay: return "7-day window"
        }
    }
}

// MARK: - Loading

enum Loader {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/usage-menubar/usage.json")

    static func load() -> Reading? {
        guard let data = try? Data(contentsOf: url),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        func number(_ parent: [String: Any]?, _ key: String) -> Double? {
            (parent?[key] as? NSNumber)?.doubleValue
        }

        func window(_ key: String) -> Window? {
            guard let raw = root[key] as? [String: Any],
                  let used = number(raw, "used_percentage") else { return nil }
            let resets = number(raw, "resets_at").map { Date(timeIntervalSince1970: $0) }

            // Sort by spend, then by name so equal shares hold a stable order
            // instead of reshuffling on every 5s refresh.
            let buckets = (raw["attribution"] as? [String: Any] ?? [:])
                .compactMap { key, value -> (model: String, points: Double)? in
                    guard let points = (value as? NSNumber)?.doubleValue else { return nil }
                    return (model: key, points: points)
                }
                .sorted { ($0.points, $1.model) > ($1.points, $0.model) }

            return Window(usedPercentage: used, resetsAt: resets, attribution: buckets)
        }

        let context = root["context"] as? [String: Any]
        return Reading(
            fiveHour: window("five_hour"),
            sevenDay: window("seven_day"),
            contextRemainingPercentage: number(context, "remaining_percentage")
                ?? number(context, "used_percentage").map { 100 - $0 },
            contextWindowSize: number(context, "context_window_size"),
            model: root["model"] as? String,
            rateObservedAt: number(root, "rate_observed_at").map { Date(timeIntervalSince1970: $0) }
        )
    }
}

// MARK: - Formatting

enum Format {
    static func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }

    /// "in 1h 42m", "in 3d 4h", "any moment now"
    static func countdown(to date: Date) -> String {
        let seconds = Int(date.timeIntervalSinceNow)
        if seconds <= 60 { return "any moment now" }
        let minutes = seconds / 60
        let hours = minutes / 60
        let days = hours / 24
        if days >= 1 { return "in \(days)d \(hours % 24)h" }
        if hours >= 1 { return "in \(hours)h \(minutes % 60)m" }
        return "in \(minutes)m"
    }

    /// "2:15 PM" for today, "Tue 2:15 PM" otherwise.
    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate(
            Calendar.current.isDateInToday(date) ? "jmm" : "EEE jmm"
        )
        return formatter.string(from: date)
    }

    /// "just now", "12s ago", "4m ago", "2h ago", "3d ago"
    static func age(_ date: Date) -> String {
        let seconds = Int(-date.timeIntervalSinceNow)
        if seconds < 5 { return "just now" }
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        return "\(hours / 24)d ago"
    }
}

// MARK: - App

/// Menu bar colours resolved at draw time.
///
/// A colour baked into an attributed string is resolved against whatever
/// appearance happens to be current when the string is built, which is not
/// the menu bar's. That is how `labelColor` ends up drawing near-black on a
/// dark menu bar — the "grey" people report. A dynamic colour defers the
/// choice until AppKit draws, so it always matches the bar.
///
/// Pure white rather than `labelColor` because labelColor carries ~85% alpha,
/// and over the translucent bar that reads as grey rather than white.
enum BarColor {
    static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    /// The number itself.
    static let primary = dynamic(dark: .white, light: .black)

    /// The 5h/7d marker, and any state that means "this is not a live figure".
    static let dimmed = dynamic(
        dark: NSColor(white: 1, alpha: 0.55),
        light: NSColor(white: 0, alpha: 0.55)
    )
}

final class UsageController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var timer: Timer?
    private var reading: Reading?

    /// A reading older than this is no longer trustworthy as "current", because
    /// usage decays on its own as the window rolls forward.
    private let stalenessThreshold: TimeInterval = 15 * 60

    private var showBreakdown: Bool {
        get {
            UserDefaults.standard.object(forKey: "showBreakdown") as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "showBreakdown")
            refresh()
        }
    }

    private var displayMode: DisplayMode {
        get { DisplayMode(rawValue: UserDefaults.standard.string(forKey: "displayMode") ?? "") ?? .lowest }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "displayMode")
            refresh()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.toolTip = "Claude usage remaining"

        refresh()
        rebuildMenu()

        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: Menu bar title

    private var isStale: Bool {
        guard let observed = reading?.rateObservedAt else { return true }
        return -observed.timeIntervalSinceNow > stalenessThreshold
    }

    /// The window driving the menu bar number, plus a marker when "lower" had to pick.
    private func headline() -> (window: Window, marker: String)? {
        guard let reading else { return nil }
        switch displayMode {
        case .fiveHour:
            return reading.fiveHour.map { ($0, "") }
        case .sevenDay:
            return reading.sevenDay.map { ($0, "") }
        case .lowest:
            switch (reading.fiveHour, reading.sevenDay) {
            case let (five?, seven?):
                return five.remainingPercentage <= seven.remainingPercentage
                    ? (five, "5h") : (seven, "7d")
            case let (five?, nil): return (five, "5h")
            case let (nil, seven?): return (seven, "7d")
            case (nil, nil): return nil
            }
        }
    }

    private func color(for remaining: Double) -> NSColor {
        if isStale { return BarColor.dimmed }
        if remaining <= 10 { return .systemRed }
        if remaining <= 25 { return .systemOrange }
        return BarColor.primary
    }

    private func refresh() {
        reading = Loader.load()

        guard let (window, marker) = headline() else {
            statusItem.button?.attributedTitle = title("--%", color: BarColor.dimmed, marker: "")
            statusItem.button?.toolTip = "No Claude usage data yet — see the menu"
            return
        }

        let remaining = window.remainingPercentage
        statusItem.button?.attributedTitle = title(
            Format.percent(remaining),
            color: color(for: remaining),
            marker: displayMode == .lowest ? marker : ""
        )
        statusItem.button?.toolTip = isStale
            ? "Last reading \(reading?.rateObservedAt.map(Format.age) ?? "unknown")"
            : "\(Format.percent(remaining)) of your Claude usage remaining"
    }

    /// Monospaced digits so the width doesn't jitter as the number changes.
    private func title(_ text: String, color: NSColor, marker: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        if !marker.isEmpty {
            result.append(NSAttributedString(string: marker + " ", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: BarColor.dimmed,
            ]))
        }
        result.append(NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: color,
        ]))
        return result
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        if let reading, !reading.isEmpty {
            menu.addItem(caption("Account-wide limits — all models share these"))
            addWindowRows(reading)
        } else {
            let item = NSMenuItem(title: "Waiting for a Claude Code session", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            menu.addItem(caption(
                "Usage limits arrive with the first API response of a session."
            ))
        }

        if let remaining = reading?.contextRemainingPercentage {
            menu.addItem(.separator())
            var text = "Session context  \(Format.percent(remaining)) left"
            if let size = reading?.contextWindowSize {
                text += "  of \(Int(size / 1000))k"
            }
            menu.addItem(caption(text))
        }

        menu.addItem(.separator())
        menu.addItem(caption(freshnessLine()))

        menu.addItem(.separator())
        let modeItem = NSMenuItem(title: "Show in menu bar", action: nil, keyEquivalent: "")
        let modeMenu = NSMenu()
        for mode in DisplayMode.allCases {
            let item = NSMenuItem(title: mode.label, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == displayMode ? .on : .off
            modeMenu.addItem(item)
        }
        modeItem.submenu = modeMenu
        menu.addItem(modeItem)

        let breakdownItem = NSMenuItem(
            title: "Break down by model",
            action: #selector(toggleBreakdown),
            keyEquivalent: ""
        )
        breakdownItem.target = self
        breakdownItem.state = showBreakdown ? .on : .off
        menu.addItem(breakdownItem)

        let quit = NSMenuItem(
            title: "Quit",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        // Target NSApp explicitly: with no key window there is no responder
        // chain to resolve terminate(_:) through.
        quit.target = NSApp
        menu.addItem(quit)
    }

    private func addWindowRows(_ reading: Reading) {
        func row(_ label: String, _ window: Window?) {
            guard let window else { return }
            let remaining = window.remainingPercentage
            let item = NSMenuItem(title: "\(label)   \(Format.percent(remaining)) left", action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.attributedTitle = NSAttributedString(string: item.title, attributes: [
                .font: NSFont.menuFont(ofSize: 13),
                .foregroundColor: color(for: remaining),
            ])
            menu.addItem(item)
            if let resets = window.resetsAt {
                menu.addItem(caption("resets \(Format.clock(resets)), \(Format.countdown(to: resets))"))
            }
            if showBreakdown { addBreakdown(window) }
        }

        row("5-hour session", reading.fiveHour)
        if reading.fiveHour != nil && reading.sevenDay != nil { menu.addItem(.separator()) }
        row("7-day week", reading.sevenDay)
    }

    /// Per-model spend inside one window. Rows are percentage points of the
    /// limit, so they sum to the consumed share rather than to 100.
    private func addBreakdown(_ window: Window) {
        let untracked = window.untrackedPoints
        guard !window.attribution.isEmpty || untracked >= 0.5 else { return }

        menu.addItem(caption("of the \(Format.percent(window.usedPercentage)) used —"))

        let width = ([window.attribution.map(\.model), untracked >= 0.5 ? ["untracked"] : []]
            .flatMap { $0 }
            .map(\.count)
            .max() ?? 0) + 2

        func row(_ name: String, _ points: Double, dimmed: Bool) {
            let padded = name.padding(toLength: width, withPad: " ", startingAt: 0)
            // One decimal throughout: it keeps the column aligned, and whole
            // numbers would collapse several small models onto the same "0%".
            let value = String(format: "%.1f%%", points)
            let item = NSMenuItem(title: "      \(padded)\(value)", action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.attributedTitle = NSAttributedString(string: item.title, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: dimmed ? NSColor.tertiaryLabelColor : NSColor.secondaryLabelColor,
            ])
            menu.addItem(item)
        }

        for bucket in window.attribution { row(bucket.model, bucket.points, dimmed: false) }
        if untracked >= 0.5 { row("untracked", untracked, dimmed: true) }
    }

    private func freshnessLine() -> String {
        guard let observed = reading?.rateObservedAt else {
            return "No reading yet"
        }
        let age = Format.age(observed)
        let model = reading?.model.map { " on \($0)" } ?? ""
        return isStale
            ? "Last reading \(age)\(model) — no session since"
            : "Updated \(age)\(model)"
    }

    private func caption(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.menuFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        return item
    }

    // MARK: Headless dump
    //
    // `ClaudeUsage --dump` prints what the menu bar and menu would currently
    // show, without starting the UI. Verification and bug reports both need it.

    func dump() {
        reading = Loader.load()
        print("cache:   \(Loader.url.path)")
        print("exists:  \(FileManager.default.fileExists(atPath: Loader.url.path))")
        print("mode:    \(displayMode.label)")
        print("stale:   \(isStale)")
        if let (window, marker) = headline() {
            let shown = displayMode == .lowest && !marker.isEmpty ? "\(marker) " : ""
            print("menubar: \(shown)\(Format.percent(window.remainingPercentage))")
        } else {
            print("menubar: --%")
        }
        print("model:   \(reading?.model ?? "unknown")")
        let hook = responds(to: Selector(("menuNeedsUpdate:")))
        print("delegate: menuNeedsUpdate: \(hook ? "registered" : "MISSING — menu will not populate")")
        print("timer:   \(timer?.isValid == true ? "valid" : "not started (dump exits before launch)")")
        print("menu:")
        rebuildMenu()
        for item in menu.items {
            if item.isSeparatorItem {
                print("  ---")
            } else {
                print("  \(item.title)")
            }
        }
    }

    @objc private func toggleBreakdown() {
        showBreakdown = !showBreakdown
        rebuildMenu()
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = DisplayMode(rawValue: raw) else { return }
        displayMode = mode
    }
}

let app = NSApplication.shared
let controller = UsageController()
app.delegate = controller
app.setActivationPolicy(.accessory)

if CommandLine.arguments.contains("--dump") {
    controller.dump()
    exit(0)
}

app.run()
