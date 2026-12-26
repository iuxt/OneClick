import SwiftUI

struct AboutSettingsTabView: View {
    @ObservedObject var updateManager: UpdateManager

    var body: some View {
        SettingsSection {
            HStack(alignment: .center, spacing: 20) {
                Image("Logo")
                    .resizable().scaledToFit()
                    .frame(width: 68, height: 68)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "Cat")
                        .font(.title2.weight(.semibold))
                    Text(String(format: AppLocalization.localized("Version %@"),
                                versionValue("CFBundleShortVersionString")))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(appLocalized: "A home for the tools that make everyday work on your Mac easier.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(AppLocalization.localized("Check for Updates"), action: updateManager.checkForUpdates)
                        .disabled(!updateManager.canCheckForUpdates)
                }
                Spacer(minLength: 0)
            }
            .padding(24)
        }
    }

    private func versionValue(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? AppLocalization.localized("Unknown")
    }
}
