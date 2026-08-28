// claude-usage-tap
//
// Runs as Claude Code's `statusLine.command`. Claude Code pipes a JSON payload
// to stdin on every statusline render; the parts we care about are:
//
//   rate_limits.five_hour.{used_percentage,resets_at}
//   rate_limits.seven_day.{used_percentage,resets_at}
//   context_window.{remaining_percentage,used_percentage,context_window_size}
//   model.{id,display_name}
//
// We persist those to ~/.claude/usage-menubar/usage.json for the menu bar app,
// then print a statusline to stdout so wiring this up doesn't cost you one.
//
// The API reports one account-wide utilization figure per window, with no
// per-model split. Each render does name the active model, though, so we
// attribute every *increase* in utilization to whichever model was live when we
// observed it. See `attribute` for what that can and cannot tell you.
//
// Usage:
//   claude-usage-tap                     write cache, print our statusline
//   claude-usage-tap --exec "<command>"  write cache, then hand the same JSON
//                                        to <command> and print its output
//                                        instead (chain an existing statusline)
//   claude-usage-tap --quiet             write cache, print nothing

import Foundation

// MARK: - Paths

let home = FileManager.default.homeDirectoryForCurrentUser
let cacheDir = home.appendingPathComponent(".claude/usage-menubar", isDirectory: true)
let cacheURL = cacheDir.appendingPathComponent("usage.json")

// MARK: - Arguments

var execCommand: String?
var quiet = false
do {
    var args = Array(CommandLine.arguments.dropFirst())
    while let arg = args.first {
        args.removeFirst()
        switch arg {
        case "--exec":
            execCommand = args.first
            if !args.isEmpty { args.removeFirst() }
        case "--quiet":
            quiet = true
        case "--help", "-h":
            print("""
            claude-usage-tap — Claude Code statusLine hook that records usage limits.

              --exec <command>   chain an existing statusline command
              --quiet            write the cache, print nothing
            """)
            exit(0)
        default:
            break
        }
    }
}

// MARK: - Read the payload

let stdinData = FileHandle.standardInput.readDataToEndOfFile()
let payload = (try? JSONSerialization.jsonObject(with: stdinData)) as? [String: Any] ?? [:]

func dict(_ parent: [String: Any]?, _ key: String) -> [String: Any]? {
    parent?[key] as? [String: Any]
}

func number(_ parent: [String: Any]?, _ key: String) -> Double? {
    (parent?[key] as? NSNumber)?.doubleValue
}

func string(_ parent: [String: Any]?, _ key: String) -> String? {
    parent?[key] as? String
}

let now = Date().timeIntervalSince1970
let modelName = string(dict(payload, "model"), "display_name")

// MARK: - Merge with the previous cache
//
// `rate_limits` is absent for non-subscribers, and absent for a subscriber until
// the session's first API response lands. A render without it must not wipe a
// good reading, so windows carry their own observation timestamp and survive
// payloads that omit them.

var cache: [String: Any] = [:]
if let existing = try? Data(contentsOf: cacheURL),
   let parsed = (try? JSONSerialization.jsonObject(with: existing)) as? [String: Any] {
    cache = parsed
}

/// Splits a window's consumed percentage across the models that consumed it.
///
/// Utilization within a window only ever climbs, so each render's increase over
/// the last one is spend we can pin on the model named in that same payload.
/// Three things this deliberately does not pretend to know:
///
///   * Spend between renders. If you switch models inside one interval, the
///     whole delta lands on the model that happened to be active at the end.
///   * Spend from anywhere else — claude.ai, Claude Desktop, another machine, or
///     any time this tap was not running. That lands in the untracked remainder,
///     which the menu shows rather than hiding.
///   * Spend from before tracking started. The first render sets the baseline,
///     so pre-existing usage is untracked too.
///
/// The remainder is not stored: it is `used_percentage` minus the buckets, so it
/// stays correct on its own as the buckets and the total move.
func attribute(previous: [String: Any]?, used: Double, resetsAt: Double?) -> [String: Double] {
    var buckets = (previous?["attribution"] as? [String: Double]) ?? [:]
    let previousUsed = number(previous, "used_percentage")
    let previousResets = number(previous, "resets_at")

    // A different reset time means a different window; nothing carries over.
    guard previousResets == resetsAt, let previousUsed else { return [:] }

    let delta = used - previousUsed
    if delta > 0 {
        // With no model named, the delta stays in the untracked remainder,
        // which is the honest place for it.
        if let modelName { buckets[modelName, default: 0] += delta }
    } else if delta < 0 {
        // Utilization is not supposed to fall inside a window. If it does,
        // scale the buckets so they never claim more than the total.
        let total = buckets.values.reduce(0, +)
        if total > used, total > 0 {
            for (key, value) in buckets { buckets[key] = value * (used / total) }
        }
    }

    // Drop dust so the menu doesn't sprout rows for rounding noise.
    return buckets.filter { $0.value >= 0.05 }
}

func window(_ limits: [String: Any]?, _ key: String) -> [String: Any]? {
    guard let raw = dict(limits, key), let used = number(raw, "used_percentage") else { return nil }
    let resetsAt = number(raw, "resets_at")

    var out: [String: Any] = ["used_percentage": used]
    if let resetsAt { out["resets_at"] = resetsAt }

    let buckets = attribute(previous: dict(cache, key), used: used, resetsAt: resetsAt)
    if !buckets.isEmpty { out["attribution"] = buckets }
    return out
}

let limits = dict(payload, "rate_limits")
let fiveHour = window(limits, "five_hour")
let sevenDay = window(limits, "seven_day")

if fiveHour != nil || sevenDay != nil {
    // Assign each window independently: one can expire out of the payload
    // (its resets_at passed) while the other is still reported.
    cache["five_hour"] = fiveHour
    cache["seven_day"] = sevenDay
    cache["rate_observed_at"] = now
}

if let contextWindow = dict(payload, "context_window") {
    var out: [String: Any] = [:]
    if let remaining = number(contextWindow, "remaining_percentage") {
        out["remaining_percentage"] = remaining
    } else if let used = number(contextWindow, "used_percentage") {
        out["remaining_percentage"] = 100 - used
    }
    if let size = number(contextWindow, "context_window_size") { out["context_window_size"] = size }
    cache["context"] = out.isEmpty ? nil : out
}

cache["schema"] = 2
cache["written_at"] = now
if let modelName { cache["model"] = modelName }
if let modelID = string(dict(payload, "model"), "id") { cache["model_id"] = modelID }
if let dir = string(dict(payload, "workspace"), "current_dir") ?? string(payload, "cwd") {
    cache["cwd"] = dir
}
if let session = string(payload, "session_id") { cache["session_id"] = session }

// MARK: - Write atomically
//
// Concurrent sessions all write this file. Rate limits are account-wide, so
// last-writer-wins is the correct outcome for the totals; for attribution it
// means interleaved renders each credit their own model, which is the best
// available answer from a single shared counter.

do {
    try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(withJSONObject: cache, options: [.sortedKeys])
    let temp = cacheDir.appendingPathComponent("usage.json.\(ProcessInfo.processInfo.processIdentifier).tmp")
    try data.write(to: temp, options: .atomic)
    _ = try FileManager.default.replaceItemAt(cacheURL, withItemAt: temp)
} catch {
    // A failed cache write must never break the statusline.
    FileHandle.standardError.write("claude-usage-tap: \(error.localizedDescription)\n".data(using: .utf8)!)
}

// MARK: - Statusline output

if quiet { exit(0) }

if let execCommand, !execCommand.isEmpty {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", execCommand]
    let input = Pipe()
    process.standardInput = input
    do {
        try process.run()
        input.fileHandleForWriting.write(stdinData)
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        exit(process.terminationStatus)
    } catch {
        FileHandle.standardError.write("claude-usage-tap: --exec failed: \(error.localizedDescription)\n".data(using: .utf8)!)
        exit(1)
    }
}

let dim = "\u{1B}[2m"
let reset = "\u{1B}[0m"

func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

func remaining(_ key: String) -> String? {
    guard let used = number(dict(cache, key), "used_percentage") else { return nil }
    return percent(100 - used)
}

var segments: [String] = []
if let dir = cache["cwd"] as? String {
    segments.append(URL(fileURLWithPath: dir).lastPathComponent)
}
if let model = cache["model"] as? String { segments.append(model) }
if let ctx = number(dict(cache, "context"), "remaining_percentage") {
    segments.append("ctx \(percent(ctx)) left")
}
if let value = remaining("five_hour") { segments.append("5h \(value) left") }
if let value = remaining("seven_day") { segments.append("7d \(value) left") }

print(segments.joined(separator: "\(dim) · \(reset)"))
