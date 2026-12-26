import SwiftUI

struct GeneratePGPKeySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var email = ""
    @State private var passphrase = ""
    @State private var confirmation = ""
    @State private var expiration = PGPKeyExpiration.oneYear
    @State private var generating = false
    @State private var error: String?
    let onGenerated: (String) -> Void

    private var identity: PGPKeyIdentity {
        PGPKeyIdentity(name: name, email: email)
    }

    private var canGenerate: Bool {
        identity.userID != nil && PGPKeyIdentity.supportsPassphrase(passphrase)
            && passphrasesMatch && !generating
    }

    private var passphrasesMatch: Bool { passphrase.utf8.elementsEqual(confirmation.utf8) }

    var body: some View {
        SettingsSheet(title: "Generate Key Pair") {
            SettingsEditor {
                SettingsSection {
                    SettingsRow { SettingsTextField(title: "Name", text: $name, prompt: Text("")) }
                    SettingsRow { SettingsTextField(title: "Email", text: $email, prompt: Text("")) }
                    SettingsRow {
                        SettingsPicker("Validity Period", selection: $expiration) {
                            ForEach(PGPKeyExpiration.allCases, id: \.self) {
                                Text(appLocalized: $0.titleKey).tag($0)
                            }
                        }
                    }
                }
                .disabled(generating)
                SettingsSection(footer: "The passphrase protects your new private key.") {
                    SettingsRow { passwordField("Passphrase", text: $passphrase) }
                    SettingsRow { passwordField("Confirm Passphrase", text: $confirmation) }
                }
                .disabled(generating)
                if let error {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                } else if !confirmation.isEmpty && !passphrasesMatch {
                    Text(appLocalized: "Passphrases do not match.").foregroundStyle(.red)
                }
            }
        } footer: {
            if generating {
                ProgressView().controlSize(.small)
                Text(appLocalized: "Generating Key Pair…").foregroundStyle(.secondary)
            }
            Spacer()
            Button(AppLocalization.localized("Cancel")) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(generating)
            Button(AppLocalization.localized("Generate Key Pair"), action: generate)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canGenerate)
        }
        .interactiveDismissDisabled(generating)
        .frame(width: 540, height: 470)
    }

    private func passwordField(_ title: String, text: Binding<String>) -> some View {
        LabeledContent(AppLocalization.localized(title)) {
            SecureField(AppLocalization.localized(title), text: text, prompt: Text(""))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 330)
        }
    }

    private func generate() {
        guard canGenerate else { return }
        let identity = self.identity
        let password = passphrase
        let expiration = self.expiration
        error = nil
        generating = true
        passphrase = ""
        confirmation = ""
        Task {
            do {
                let fingerprint = try await PGPService.generateKey(identity: identity, passphrase: password, expires: expiration)
                generating = false
                onGenerated(fingerprint)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                generating = false
            }
        }
    }
}
