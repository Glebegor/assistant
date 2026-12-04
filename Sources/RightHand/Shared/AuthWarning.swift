import SwiftUI

/// A sign-in that stopped working (expired, revoked or a rejected key), recognised from the
/// error text, and how to fix it: Google and Outlook sign in again right away in the browser,
/// the rest open the Settings page where the key or the sign-in is.
enum AuthIssue: Equatable {
    case google, outlook, copilot, apiKey, notion, clickUp, jira

    static func from(_ message: String) -> AuthIssue? {
        let known: [(String, AuthIssue)] = [
            (L("Google sign-in expired. Sign in again in Settings → Services."), .google),
            (L("Google isn't connected. Sign in in Settings → Services."), .google),
            (L("Outlook sign-in expired. Sign in again in Settings → Services."), .outlook),
            (L("GitHub signed you out of Copilot. Sign in again in Settings → Assistant."), .copilot),
            (L("The API key was rejected. Check it in Settings → Assistant."), .apiKey),
            (L("Notion rejected the token. Check it in Settings → Tasks."), .notion),
            (L("ClickUp rejected the token. Check it in Settings → Services."), .clickUp),
            (L("Jira rejected the email or token. Check them in Settings → Services."), .jira),
        ]
        return known.first { message.contains($0.0) }?.1
    }

    var settingsPage: SettingsPage {
        switch self {
        case .copilot, .apiKey: .assistant
        default: .services
        }
    }

    /// Signs in straight from the warning (no Settings needed).
    var signsInDirectly: Bool {
        switch self {
        case .google: GoogleAuth.clientID != nil
        case .outlook: Outlook.clientID != nil
        default: false
        }
    }

    var buttonTitle: String {
        switch self {
        case .google, .outlook, .copilot: L("Sign in again")
        default: L("Fix in Settings")
        }
    }
}

/// The orange warning line, with a button to sign in again when the problem is a sign-in.
struct AuthWarning: View {
    let message: String
    var systemImage = "exclamationmark.triangle.fill"
    var color: Color = .orange
    let openSettings: () -> Void
    /// Runs after signing in again worked, e.g. to load the data again.
    var onSignedIn: () -> Void = {}
    @State private var isSigningIn = false
    @State private var signInError: String?

    var body: some View {
        let issue = AuthIssue.from(message)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Label(message, systemImage: systemImage)
                    .foregroundStyle(color)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let issue {
                    Button {
                        fix(issue)
                    } label: {
                        HStack(spacing: 4) {
                            if isSigningIn { ProgressView().controlSize(.mini) }
                            else { Image(systemName: "arrow.clockwise.circle.fill") }
                            Text(verbatim: issue.buttonTitle)
                        }
                    }
                    .buttonStyle(.notchPill(prominent: true, tint: color))
                    .disabled(isSigningIn)
                    .fixedSize()
                }
            }
            if let signInError {
                Text(verbatim: signInError).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func fix(_ issue: AuthIssue) {
        guard issue.signsInDirectly else {
            UserDefaults.standard.set(issue.settingsPage.rawValue, forKey: "settings.page")
            openSettings()
            return
        }
        isSigningIn = true
        signInError = nil
        Task {
            do {
                switch issue {
                case .google: try await GoogleAuth.signInAgain()
                case .outlook: if let id = Outlook.clientID { try await Outlook.signIn(clientID: id) }
                default: break
                }
                onSignedIn()
            } catch {
                signInError = error.localizedDescription
            }
            isSigningIn = false
        }
    }
}
