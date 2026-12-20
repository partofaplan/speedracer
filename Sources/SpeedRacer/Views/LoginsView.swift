import AppKit
import SpeedRacerCore
import SwiftUI

/// Settings → Logins: the user names, passwords and tokens automations may use on the user's behalf.
struct LoginSettings: View {
    @Environment(AppState.self) private var state
    @ViewState private var editing: LoginDraft?
    @ViewState private var error: String?

    var body: some View {
        let center = state.automations
        Form {
            Section {
                if center.logins.isEmpty {
                    Text("No logins saved.")
                        .foregroundStyle(.secondary)
                }
                ForEach(center.logins) { login in
                    HStack {
                        Image(systemName: "key.fill")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(login.label)
                            Text("\(login.hosts.joined(separator: ", ")) · \(login.kind.title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("Edit…") { editing = LoginDraft(login) }
                        Button("Delete…") { delete(login) }
                    }
                }
                Button("Add a Login…") { editing = LoginDraft() }
                if let error {
                    Text(error).foregroundStyle(.orange).font(.callout)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("A login lets an automation reach a site or service as you, without you typing the password each time.")
                    Text("The password or token is kept encrypted in your Mac's keychain, in an item that belongs to SpeedRacer. It is never written to SpeedRacer's own files, never shown again after you save it, and never given to the model: when an automation you have allowed asks for a page on the login's site, SpeedRacer adds the login to that request itself. It is sent to that site only, over a secure connection.")
                }
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { draft in
            LoginEditor(draft: draft)
        }
    }

    private func delete(_ login: Credential) {
        let users = state.automations.automations(using: login.id)
        let alert = NSAlert()
        alert.messageText = "Delete the login “\(login.label)”?"
        alert.informativeText = users.isEmpty
            ? "Its password is removed from the keychain. This cannot be undone."
            : "Its password is removed from the keychain, and \(users.map { "“\($0.name)”" }.joined(separator: ", ")) will no longer be able to sign in. This cannot be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try state.automations.deleteLogin(login.id)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// A login being added or edited. The secret fields start empty even for a saved login:
/// what is in the keychain is never read back into the window.
struct LoginDraft: Identifiable {
    let id: UUID
    let isNew: Bool
    var label = ""
    var sites = ""
    var kind = Credential.Kind.bearer
    var headerName = ""
    var loginURL = ""
    var usernameField = "username"
    var passwordField = "password"
    var username = ""
    var password = ""

    init() {
        id = UUID()
        isNew = true
    }

    init(_ login: Credential) {
        id = login.id
        isNew = false
        label = login.label
        sites = login.hosts.joined(separator: ", ")
        kind = login.kind
        headerName = login.headerName ?? ""
        loginURL = login.loginURL ?? ""
        usernameField = login.usernameField ?? "username"
        passwordField = login.passwordField ?? "password"
    }

    var credential: Credential {
        var login = Credential(label: label.trimmingCharacters(in: .whitespaces), hosts: sites.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map(String.init), kind: kind)
        login.id = id
        if kind == .header { login.headerName = headerName.trimmingCharacters(in: .whitespaces) }
        if kind == .form {
            login.loginURL = loginURL.trimmingCharacters(in: .whitespaces)
            login.usernameField = usernameField.trimmingCharacters(in: .whitespaces)
            login.passwordField = passwordField.trimmingCharacters(in: .whitespaces)
        }
        return login
    }
}

struct LoginEditor: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @ViewState var draft: LoginDraft
    @ViewState private var error: String?

    private var secretName: String {
        switch draft.kind {
        case .basic, .form: return "Password"
        case .bearer: return "Token"
        case .header: return "Key"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $draft.label, prompt: Text("GitHub"))
                    TextField("Site", text: $draft.sites, prompt: Text(verbatim: "api.github.com"))
                } footer: {
                    Text("The site is the only place this login is ever sent. It covers the site's subdomains; list several sites with commas.")
                        .foregroundStyle(.secondary)
                }
                Section {
                    Picker("How the site takes it", selection: $draft.kind) {
                        ForEach(Credential.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if draft.kind == .header {
                        TextField("Header name", text: $draft.headerName, prompt: Text("X-API-Key"))
                    }
                    if draft.kind == .form {
                        TextField("Sign-in address", text: $draft.loginURL, prompt: Text(verbatim: "https://example.org/login"))
                        TextField("User name field", text: $draft.usernameField)
                        TextField("Password field", text: $draft.passwordField)
                    }
                    if draft.kind.needsUsername {
                        TextField("User name", text: $draft.username)
                            .textContentType(.username)
                    }
                    SecureField(secretName, text: $draft.password, prompt: Text(draft.isNew ? "" : "Unchanged"))
                } footer: {
                    Text(kindNote)
                        .foregroundStyle(.secondary)
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 500, height: draft.kind == .form ? 560 : 470)
    }

    private var kindNote: String {
        let kept = draft.isNew ? "" : " Leave the \(secretName.lowercased()) empty to keep the one already saved."
        switch draft.kind {
        case .bearer:
            return "For services that give you an API token or personal access token. This is the most dependable kind." + kept
        case .header:
            return "For services that want an API key in a header they name." + kept
        case .basic:
            return "For sites that ask with the browser's own user-name-and-password box." + kept
        case .form:
            return "For simple sites with a sign-in page. SpeedRacer posts the user name and password to the sign-in address once per run and keeps the site's cookie for that run. Sites that need a code, a captcha or a script-driven sign-in will not work this way." + kept
        }
    }

    private func save() {
        // A change of user name with no new password cannot be stored: the two are kept as one item
        // and the old one is not read back here.
        var secret: CredentialSecret?
        if !draft.password.isEmpty {
            secret = CredentialSecret(username: draft.kind.needsUsername ? draft.username : "", password: draft.password)
        } else if draft.isNew {
            error = "Enter the \(secretName.lowercased())."
            return
        } else if draft.kind.needsUsername, !draft.username.isEmpty {
            error = "To change the user name, enter the password again as well."
            return
        }
        if draft.kind.needsUsername, secret != nil, draft.username.isEmpty {
            error = "Enter the user name."
            return
        }
        do {
            try state.automations.saveLogin(draft.credential, secret: secret)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
