import AppKit
import SwiftUI

/// Server tab: is the home server up, which mode it's in (switch with one click), what its
/// status reports, and how to connect (copy the commands or open them in Terminal).
struct ServerView: View {
    let server: HomeServer
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            modeSwitch
            if let error = server.errorMessage { problem(error) }
            HStack(alignment: .top, spacing: 10) {
                checks
                connection.frame(width: 262)
            }
        }
        .task {
            // Fresh while the tab is open; nothing runs when it's closed.
            while !Task.isCancelled {
                server.refreshIfStale()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            let color: Color = server.lastChecked == nil && server.errorMessage == nil ? .gray : (server.isOnline ? .green : .red)
            Circle().fill(color).frame(width: 8, height: 8).shadow(color: color.opacity(0.8), radius: 4)
            Text("Home server").font(.headline)
            Text(verbatim: server.isOnline ? L("online") : (server.errorMessage != nil ? L("offline") : "…"))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            if server.isBusy {
                ProgressView().controlSize(.small)
            } else if let checked = server.lastChecked {
                Text(checked, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.tertiary)
            }
            Button("Refresh", systemImage: "arrow.clockwise") { server.refresh() }
                .buttonStyle(.notchPill()).labelStyle(.iconOnly)
                .disabled(server.isBusy)
                .help("Check the server again")
            Button("Server settings", systemImage: "slider.horizontal.3") {
                UserDefaults.standard.set(SettingsPage.homeServer.rawValue, forKey: "settings.page")
                openSettings()
            }
            .buttonStyle(.notchPill()).labelStyle(.iconOnly)
            .help("Addresses and users of the server")
        }
    }

    // MARK: Mode

    private var modeSwitch: some View {
        HStack(spacing: 8) {
            ForEach(HomeServer.Mode.allCases) { mode in
                let isCurrent = server.mode == mode
                let isSwitching = server.phase == .switching(mode)
                let tint: Color = mode == .work ? Theme.neon : Color(red: 0.85, green: 0.45, blue: 1.0)
                Button { if !isCurrent { server.switchTo(mode) } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: mode.systemImage)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isCurrent ? tint : .secondary)
                            .frame(width: 30, height: 30)
                            .background((isCurrent ? tint : .white).opacity(isCurrent ? 0.16 : 0.06), in: Circle())
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: mode.title).font(.system(size: 13, weight: .semibold))
                            Text(verbatim: isSwitching ? L("Switching…") : isCurrent ? (server.modeNote.map { L("Current mode") + " · " + $0 } ?? L("Current mode")) : L("Switch to it"))
                                .font(.caption2).foregroundStyle(isCurrent ? tint : .secondary)
                        }
                        Spacer()
                        if isSwitching { ProgressView().controlSize(.small) }
                        else if isCurrent { Image(systemName: "checkmark.circle.fill").foregroundStyle(tint) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background((isCurrent ? tint.opacity(0.1) : Color.white.opacity(0.04)), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(isCurrent ? tint.opacity(0.5) : .white.opacity(0.06)))
                    .shadow(color: isCurrent ? tint.opacity(0.25) : .clear, radius: 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(server.isBusy && !isSwitching && !isCurrent)
                .help(isCurrent ? L("The server is in this mode") : L("Runs “%@” on the PC", mode.rawValue))
            }
        }
    }

    // MARK: Checks

    private var checks: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                if server.checks.isEmpty {
                    Text(server.isBusy ? L("Checking…") : L("No status yet."))
                        .font(.caption).foregroundStyle(.tertiary).padding(.vertical, 6)
                }
                ForEach(server.checks) { check in
                    if !check.section.isEmpty, check.id == 0 || server.checks[check.id - 1].section != check.section {
                        Text(verbatim: check.section)
                            .font(.system(size: 9.5, weight: .semibold)).textCase(.uppercase).foregroundStyle(.tertiary)
                            .padding(.top, check.id == 0 ? 0 : 6).padding(.bottom, 1)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: icon(check.state)).font(.system(size: 10, weight: .semibold)).foregroundStyle(color(check.state))
                        Text(verbatim: check.name).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                        Text(verbatim: check.value).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .help("\(check.name): \(check.value)")
                    .contextMenu { Button("Copy") { copy("\(check.name): \(check.value)") } }
                }
                if !server.output.isEmpty {
                    Button("Copy full status", systemImage: "doc.on.doc") { copy(server.output) }
                        .buttonStyle(.plain).font(.caption2).foregroundStyle(.secondary).padding(.top, 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(10)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func icon(_ state: HomeServer.Check.State) -> String {
        switch state {
        case .ok: "checkmark.circle.fill"
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        }
    }

    private func color(_ state: HomeServer.Check.State) -> Color {
        switch state {
        case .ok: .green
        case .info: .secondary
        case .warning: .orange
        case .failed: .red
        }
    }

    // MARK: Connection

    private var connection: some View {
        let linux = HomeServerSettings.linux
        let control = HomeServerSettings.control
        let tailnetName = server.checks.lazy.compactMap { check in
            check.value.split(whereSeparator: { $0 == " " || $0 == "·" }).first { $0.contains(".ts.net") }.map(String.init)
        }.first
        return VStack(alignment: .leading, spacing: 6) {
            Text("Connect").font(.system(size: 10, weight: .semibold)).textCase(.uppercase).foregroundStyle(.secondary)
            CopyRow(label: L("Linux (WSL)"), value: linux.sshCommand, terminal: linux.sshCommand)
            CopyRow(label: L("Mode status"), value: control.sshCommand + " status", terminal: nil)
            CopyRow(label: L("Linux address"), value: linux.host, terminal: nil)
            if let tailnetName { CopyRow(label: L("Tailscale name"), value: tailnetName, terminal: nil) }
        }
        .padding(10)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: Problems

    private func problem(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange).lineLimit(3)
            if server.needsKeyUnlock {
                CopyRow(label: L("Unlock the key once, in Terminal"), value: "ssh-add --apple-use-keychain ~/.ssh/id_ed25519",
                        terminal: "ssh-add --apple-use-keychain ~/.ssh/id_ed25519")
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// A command or address with Copy (and Open in Terminal when it's something to run).
private struct CopyRow: View {
    let label: String
    let value: String
    let terminal: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label).font(.system(size: 10)).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text(verbatim: value)
                    .font(.system(size: 10.5, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 2)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10))
                        .foregroundStyle(copied ? Theme.neon : .secondary)
                }
                .buttonStyle(.plain)
                .help("Copy")
                if let terminal {
                    Button { Terminal.run(terminal) } label: {
                        Image(systemName: "terminal").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Open in Terminal")
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

/// Opens a new Terminal window running a command.
enum Terminal {
    static func run(_ command: String) {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            activate
            do script "\(escaped)"
        end tell
        """
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&error)
        }
    }
}
