import SwiftUI

/// Settings → Home Server: where the PC's mode switch and its Linux (WSL) are, and a test.
struct HomeServerSettingsPane: View {
    @AppStorage(HomeServerSettings.Key.controlHost) private var controlHost = HomeServerSettings.Default.controlHost
    @AppStorage(HomeServerSettings.Key.controlUser) private var controlUser = HomeServerSettings.Default.controlUser
    @AppStorage(HomeServerSettings.Key.controlPort) private var controlPort = HomeServerSettings.Default.controlPort
    @AppStorage(HomeServerSettings.Key.linuxHost) private var linuxHost = HomeServerSettings.Default.linuxHost
    @AppStorage(HomeServerSettings.Key.linuxUser) private var linuxUser = HomeServerSettings.Default.linuxUser
    @AppStorage(HomeServerSettings.Key.linuxPort) private var linuxPort = HomeServerSettings.Default.linuxPort
    @State private var testResult: [String: String] = [:]
    @State private var testing: Set<String> = []

    var body: some View {
        Form {
            Section {
                fields(host: $controlHost, user: $controlUser, port: $controlPort)
                testRow("control", HomeServerSettings.control, remote: ["status"])
            } header: {
                Text("Windows: mode switch")
            } footer: {
                Text("Runs work, gaming or status here (the PC's mode.ps1 behind SSH).").foregroundStyle(.secondary)
            }

            Section {
                fields(host: $linuxHost, user: $linuxUser, port: $linuxPort)
                testRow("linux", HomeServerSettings.linux, remote: ["true"])
            } header: {
                Text("Linux (WSL)")
            } footer: {
                Text("Used for Connect and Open in Terminal on the Server tab.").foregroundStyle(.secondary)
            }

            Section {
                Text("RightHand connects with your SSH key from ssh-agent, like Terminal. If the key has a passphrase, unlock it once with `ssh-add --apple-use-keychain ~/.ssh/id_ed25519` — RightHand never asks for or keeps the passphrase.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func fields(host: Binding<String>, user: Binding<String>, port: Binding<Int>) -> some View {
        TextField("Address", text: host, prompt: Text(verbatim: "100.x.y.z"))
        TextField("User", text: user)
        TextField("Port", value: port, format: .number.grouping(.never))
    }

    private func testRow(_ key: String, _ endpoint: HomeServerSettings.Endpoint, remote: [String]) -> some View {
        HStack {
            Button("Test Connection") {
                testing.insert(key)
                testResult[key] = nil
                Task {
                    let result = await HomeServer.ssh(endpoint.arguments(remote), timeout: 25)
                    testing.remove(key)
                    testResult[key] = result.status == 0
                        ? L("Connected.")
                        : (result.timedOut ? L("No answer.") : (result.output.split(separator: "\n").last.map(String.init) ?? L("The command failed.")))
                }
            }
            .disabled(testing.contains(key))
            if testing.contains(key) { ProgressView().controlSize(.small) }
            if let text = testResult[key] {
                Text(verbatim: text).font(.caption).lineLimit(2)
                    .foregroundStyle(text == L("Connected.") ? .green : .orange)
            }
        }
    }
}
