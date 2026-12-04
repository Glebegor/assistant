import Foundation
import Observation

/// Where the home server is: the Windows PC (mode control over SSH on its own port) and its
/// WSL Linux, both reached through Tailscale. Settings → Home Server.
enum HomeServerSettings {
    enum Key {
        static let controlHost = "server.controlHost"
        static let controlUser = "server.controlUser"
        static let controlPort = "server.controlPort"
        static let linuxHost = "server.linuxHost"
        static let linuxUser = "server.linuxUser"
        static let linuxPort = "server.linuxPort"
    }

    enum Default {
        static let controlHost = "100.123.101.57"
        static let controlUser = "glebe"
        static let controlPort = 2222
        static let linuxHost = "100.71.48.99"
        static let linuxUser = "glebegor"
        static let linuxPort = 22
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            Key.controlHost: Default.controlHost, Key.controlUser: Default.controlUser, Key.controlPort: Default.controlPort,
            Key.linuxHost: Default.linuxHost, Key.linuxUser: Default.linuxUser, Key.linuxPort: Default.linuxPort,
        ])
    }

    static var control: Endpoint {
        Endpoint(host: string(Key.controlHost), user: string(Key.controlUser), port: UserDefaults.standard.integer(forKey: Key.controlPort))
    }

    static var linux: Endpoint {
        Endpoint(host: string(Key.linuxHost), user: string(Key.linuxUser), port: UserDefaults.standard.integer(forKey: Key.linuxPort))
    }

    private static func string(_ key: String) -> String {
        (UserDefaults.standard.string(forKey: key) ?? "").trimmingCharacters(in: .whitespaces)
    }

    struct Endpoint: Equatable, Sendable {
        var host: String
        var user: String
        var port: Int

        /// "ssh -p 2222 glebe@100.123.101.57" (the port only when it isn't 22).
        var sshCommand: String {
            "ssh " + (port != 22 && port > 0 ? "-p \(port) " : "") + "\(user)@\(host)"
        }

        /// The arguments for /usr/bin/ssh, never asking anything (it runs without a terminal).
        func arguments(_ remote: [String]) -> [String] {
            ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "StrictHostKeyChecking=accept-new",
             "-p", "\(port > 0 ? port : 22)", "\(user)@\(host)"] + remote
        }
    }
}

/// The home server's state and its mode switch (work / gaming), read with the PC's `status`
/// command over SSH. Nothing runs in the background: it's checked when you open the Server tab,
/// every minute while it's open, and after a switch.
@Observable
@MainActor
final class HomeServer {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case work, gaming
        var id: Self { self }
        var title: String { self == .work ? L("Work") : L("Gaming") }
        var systemImage: String { self == .work ? "briefcase.fill" : "gamecontroller.fill" }
    }

    /// One line of the status: "[ OK ] Docker: active  containers 0/0 running".
    struct Check: Identifiable, Hashable, Sendable {
        enum State: Sendable { case ok, info, warning, failed }
        let id: Int
        let state: State
        /// The heading it's under ("Windows host"), empty when there is none.
        let section: String
        let name: String
        let value: String
    }

    enum Phase: Equatable {
        case idle, checking, switching(Mode)
    }

    private(set) var mode: Mode?
    /// What the PC adds after the mode, e.g. "WSL stopped".
    private(set) var modeNote: String?
    private(set) var checks: [Check] = []
    private(set) var output = ""
    private(set) var phase: Phase = .idle
    private(set) var errorMessage: String?
    private(set) var lastChecked: Date?
    /// True when the SSH key needs its passphrase (it isn't loaded in ssh-agent).
    private(set) var needsKeyUnlock = false

    init() { HomeServerSettings.registerDefaults() }

    var isOnline: Bool { lastChecked != nil && errorMessage == nil }
    var isBusy: Bool { phase != .idle }

    /// Checks again unless it was checked in the last 20 seconds.
    func refreshIfStale() {
        if let lastChecked, Date().timeIntervalSince(lastChecked) < 20 { return }
        refresh()
    }

    func refresh() {
        guard phase == .idle else { return }
        phase = .checking
        Task {
            await run("status")
            phase = .idle
        }
    }

    func switchTo(_ mode: Mode) {
        guard phase == .idle else { return }
        phase = .switching(mode)
        Task {
            await run(mode.rawValue)
            // The switch prints its own report; read the full state after it.
            if errorMessage == nil { await run("status") }
            phase = .idle
            if errorMessage == nil {
                Notifier.shared.notify(title: L("Home server: %@ mode", (self.mode ?? mode).title),
                                       body: checks.isEmpty ? "" : L("%lld of %lld checks OK", checks.filter { $0.state == .ok }.count, checks.count),
                                       playsSound: false)
            }
        }
    }

    private func run(_ command: String) async {
        let arguments = HomeServerSettings.control.arguments([command])
        let result = await Self.ssh(arguments, timeout: command == "status" ? 25 : 120)
        output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        needsKeyUnlock = output.contains("Permission denied") || output.contains("passphrase")
        if result.status == 0 {
            errorMessage = nil
            lastChecked = Date()
            let parsed = Self.parse(output)
            // The status is the whole picture: replace what was shown, so nothing stale stays.
            if command == "status" || !parsed.checks.isEmpty { checks = parsed.checks }
            if let mode = parsed.mode { self.mode = mode; modeNote = parsed.note }
        } else {
            errorMessage = Self.explain(output, timedOut: result.timedOut)
        }
    }

    // MARK: Parsing

    /// Reads both layouts the PC prints: tagged lines ("[ OK ] Docker: active") and plain
    /// sections ("-- WSL VM ---" then "  State        Ubuntu stopped"). "MODE: GAMING (WSL stopped)"
    /// gives the mode and its note.
    static func parse(_ output: String) -> (mode: Mode?, note: String?, checks: [Check]) {
        var mode: Mode?
        var note: String?
        var checks: [Check] = []
        var section = ""
        func add(_ state: Check.State, _ name: String, _ value: String) {
            let value = value.replacingOccurrences(of: "\\s{2,}", with: " · ", options: .regularExpression)
            checks.append(Check(id: checks.count, state: state, section: section, name: name, value: value))
        }
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.uppercased().hasPrefix("MODE:") {
                let rest = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                let word = rest.prefix { $0.isLetter }
                mode = Mode(rawValue: word.lowercased())
                let extra = rest.dropFirst(word.count).trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
                note = extra.isEmpty ? nil : extra
                continue
            }
            if trimmed.hasPrefix("--") {
                section = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "- "))
                continue
            }
            if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
                let tag = trimmed[trimmed.index(after: trimmed.startIndex)..<close].trimmingCharacters(in: .whitespaces).uppercased()
                let rest = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
                let parts = rest.split(separator: ":", maxSplits: 1)
                let name = parts.first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? rest
                let value = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
                let state: Check.State = switch tag {
                case "OK": .ok
                case "!!", "WARN", "WARNING": .warning
                case "FAIL", "ERR", "ERROR", "XX": .failed
                default: .info
                }
                add(state, name, value)
                continue
            }
            // "  Name             value": the name ends at the first run of 2+ spaces.
            guard line.hasPrefix(" "), let gap = trimmed.range(of: "\\s{2,}", options: .regularExpression) else { continue }
            let name = String(trimmed[..<gap.lowerBound])
            let value = String(trimmed[gap.upperBound...])
            let lower = value.lowercased()
            let state: Check.State = lower.hasPrefix("running") || lower.hasPrefix("ok") ? .ok
                : lower.contains("error") || lower.contains("fail") ? .failed : .info
            add(state, name, value)
        }
        return (mode, note, checks)
    }

    private static func explain(_ output: String, timedOut: Bool) -> String {
        if timedOut || output.contains("timed out") || output.contains("No route") {
            return L("The server doesn't answer. Is the PC on and Tailscale connected?")
        }
        if output.contains("Permission denied") { return L("The server refused the SSH key. Unlock the key (below) or check the user name.") }
        if output.contains("Host key verification failed") || output.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") {
            return L("The server's identity changed since the last connection. Check it in Terminal before connecting.")
        }
        if output.contains("Could not resolve") { return L("The server's address can't be found. Check it in Settings → Home Server.") }
        return output.split(separator: "\n").last.map(String.init) ?? L("The command failed.")
    }

    // MARK: SSH

    struct Result: Sendable {
        let output: String
        let status: Int32
        let timedOut: Bool
    }

    /// Runs /usr/bin/ssh off the main thread; uses your ssh-agent and ~/.ssh as Terminal does.
    nonisolated static func ssh(_ arguments: [String], timeout: TimeInterval) async -> Result {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(filePath: "/usr/bin/ssh")
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                var data = Data()
                let lock = NSLock()
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    lock.lock(); data.append(chunk); lock.unlock()
                }
                var timedOut = false
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: Result(output: error.localizedDescription, status: -1, timedOut: false))
                    return
                }
                let deadline = DispatchTime.now() + timeout
                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: deadline)
                timer.setEventHandler {
                    if process.isRunning { timedOut = true; process.terminate() }
                }
                timer.resume()
                process.waitUntilExit()
                timer.cancel()
                pipe.fileHandleForReading.readabilityHandler = nil
                let rest = pipe.fileHandleForReading.readDataToEndOfFile()
                lock.lock(); data.append(rest); let all = data; lock.unlock()
                let text = String(decoding: all, as: UTF8.self)
                    .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression) // colours
                continuation.resume(returning: Result(output: text, status: process.terminationStatus, timedOut: timedOut))
            }
        }
    }
}
