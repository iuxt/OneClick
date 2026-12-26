import SwiftUI

struct PGPSettingsView: View {
    let decryption: PGPDecryptionWindowPresenter
    @EnvironmentObject private var appState: AppState
    @AppStorage(PGPOutputFormat.preferenceKey, store: .group) private var format: PGPOutputFormat = .defaultFormat
    @AppStorage(PGPOutputFormat.separateFilesKey, store: .group) private var separately = PGPOutputFormat.defaultSeparately

    var body: some View {
        SettingsSection("Context Menu") {
            SettingsRow {
                SettingsSwitch("Sign/Encrypt with PGP…", isOn: Binding(
                    get: { appState.getActionItem(rid: RCAction.pgpEncryptID)?.enabled ?? false },
                    set: { appState.setActionItemEnabled(rid: RCAction.pgpEncryptID, enabled: $0) }
                ))
            }
        }

        SettingsSection("PGP Encryption", footer: "Public-key encryption and signing use the Cat keyring.") {
            SettingsRow {
                SettingsPicker("Encrypted File Format", selection: $format) {
                    ForEach(PGPOutputFormat.allCases, id: \.self) { format in
                        Text(appLocalized: format.titleKey).tag(format)
                    }
                }
            }
            SettingsRow {
                SettingsSwitch("Encrypt each file separately by default", isOn: $separately)
            }
        }

        SettingsSection("Signature Verification") {
            SettingsRow {
                Button(FileTool.verify.title) {
                    Task {
                        if let signature = await FileTool.verify.chooseFiles().first {
                            decryption.openVerification(signature)
                        }
                    }
                }
            }
        }

        SettingsSection("PGP Decryption") {
            SettingsRow {
                Button(FileTool.decrypt.title) {
                    Task {
                        let urls = await FileTool.decrypt.chooseFiles()
                        if !urls.isEmpty { await decryption.openMessages(urls) }
                    }
                }
            }
        }

        SettingsSection("OpenPGP") {
            SettingsRow {
                LabeledContent(AppLocalization.localized("Keyring Directory")) {
                    pathValue(PGPService.keyringHome)
                }
            }
        }
    }

    private func pathValue(_ url: URL) -> some View {
        Text(url.path)
            .font(.callout.monospaced())
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .help(url.path)
    }
}
