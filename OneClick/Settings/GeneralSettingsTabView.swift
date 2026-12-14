//
//  GeneralSettingsTabView.swift
//  OneClick
//
//  Created by 李旭 on 2024/4/10.
//

import AppKit
import FinderSync
import OSLog
import SwiftUI
import UniformTypeIdentifiers

enum GeneralSettingsSection {
    case startup, permissions, management
}

@available(macOS 27, *)
struct GeneralSettingsTabView: View {
    var section: GeneralSettingsSection = .startup
    var finderExtensionStatus: FinderExtensionStatus = .unknown
    @AppLog(category: "settings-general")
    private var logger

    @EnvironmentObject private var appState: AppState
    @State private var managingSettings = false
    @State private var managementMessage: String?
    @State private var managementFailed = false
    @State private var confirmingReset = false
    @State private var backupToImport: URL?

    @AppStorage(Key.showMenuBarExtra, store: .group) private var showMenuBarExtra = true

    var body: some View {
        Group {
            switch section {
            case .startup:
                SettingsSection(footer: "If you hide the menu bar icon, open OneClick again to access settings.") {
                    SettingsRow {
                        LaunchAtLogin.Toggle { Text(appLocalized: "Launch at login") }
                    }
                    SettingsRow {
                        SettingsSwitch("Show icon in menu bar", isOn: $showMenuBarExtra)
                    }
                }
            case .permissions:
                SettingsSection(footer: FinderExtensionStatus.enableInstructions) {
                    SettingsRow {
                        SettingsItemLabel(title: AppLocalization.localized("Finder Extension"), detail: finderExtensionStatus.description) {
                            Image(systemName: finderExtensionStatus.icon).foregroundStyle(finderExtensionStatus.color)
                        }
                        Spacer()
                        Button(AppLocalization.localized("Open System Settings"), action: FinderExtensionStatus.openSystemSettings)
                    }
                }
            case .management:
                management
            }
        }
    }

    private var management: some View {
        Group {
            SettingsSection(
                "Backup",
                footer: "Backups include app settings and templates. Login items and file associations are managed separately."
            ) {
                SettingsRow {
                    Text(appLocalized: "Export Settings")
                    Spacer()
                    Button(AppLocalization.localized("Export…"), action: exportSettings)
                }
                SettingsRow {
                    Text(appLocalized: "Import Settings")
                    Spacer()
                    Button(AppLocalization.localized("Import…"), action: chooseSettingsBackup)
                }
            }
            .disabled(managingSettings)

            SettingsSection("Maintenance") {
                SettingsRow {
                    Text(appLocalized: "Logs")
                    Spacer()
                    Button(AppLocalization.localized("Export Logs…"), action: exportLogs)
                }
                SettingsRow {
                    Text(appLocalized: "Restore Defaults")
                    Spacer()
                    Button(AppLocalization.localized("Reset All Settings…")) { confirmingReset = true }
                }
            }
            .disabled(managingSettings)

            if managingSettings {
                ProgressView(AppLocalization.localized("Working on settings…"))
                    .controlSize(.small)
            } else if let managementMessage {
                Label(managementMessage, systemImage: managementFailed ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(managementFailed ? Color.orange : Color.secondary)
                    .textSelection(.enabled)
            }
        }
        .alert(Text(appLocalized: "Reset All Settings?"), isPresented: $confirmingReset) {
            Button(AppLocalization.localized("Cancel"), role: .cancel) {}
            Button(AppLocalization.localized("Reset"), role: .destructive, action: resetAllSettings)
        } message: {
            Text(appLocalized: "This restores default app settings. Login items and file associations are kept. This action cannot be undone.")
        }
        .alert(Text(appLocalized: "Import Settings"), isPresented: Binding(
            get: { backupToImport != nil }, set: { if !$0 { backupToImport = nil } }
        ), presenting: backupToImport) { url in
            Button(AppLocalization.localized("Cancel"), role: .cancel) {}
            Button(AppLocalization.localized("Import…"), role: .destructive) { importSettings(from: url) }
        } message: { url in
            Text(url.lastPathComponent + "\n" + AppLocalization.localized("Importing a backup replaces the current app settings."))
        }
    }

    // MARK: - 设置管理

    private func exportSettings() {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.propertyList]
        savePanel.nameFieldStringValue = "OneClick_Settings.plist"
        savePanel.begin { response in
            guard response == .OK, let url = savePanel.url else { return }
            performManagement {
                let snapshot = AppConfigData(apps: appState.apps, actions: appState.actions,
                                             newFiles: appState.newFiles, commonDirs: appState.cdirs)
                try await SettingsManagementService(config: appState.configService).export(snapshot, to: url)
                return AppLocalization.localized("Settings exported.")
            }
        }
    }

    private func chooseSettingsBackup() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.propertyList]
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.begin { response in
            if response == .OK { backupToImport = openPanel.url }
        }
    }

    private func importSettings(from url: URL) {
        performManagement {
            let snapshot = try await SettingsManagementService(config: appState.configService).restore(from: url)
            appState.applyConfiguration(snapshot)
            InputMethodService.shared.reloadConfiguration()
            return AppLocalization.localized("Settings imported.")
        }
    }

    private func exportLogs() {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.plainText]
        savePanel.nameFieldStringValue = "OneClick_Log.txt"
        savePanel.begin { response in
            guard response == .OK, let url = savePanel.url else { return }
            performManagement {
                try await SettingsBackupIO.exportLogs(to: url)
                return AppLocalization.localized("Logs exported.")
            }
        }
    }

    private func resetAllSettings() {
        performManagement {
            let snapshot = try SettingsManagementService(config: appState.configService).reset()
            appState.applyConfiguration(snapshot)
            InputMethodService.shared.reloadConfiguration()
            return AppLocalization.localized("Default settings restored.")
        }
    }

    private func performManagement(operation: @escaping @MainActor () async throws -> String) {
        guard !managingSettings else { return }
        managingSettings = true
        Task { @MainActor in
            defer {
                managingSettings = false
            }
            do {
                managementMessage = try await operation()
                managementFailed = false
            } catch {
                managementMessage = error.localizedDescription
                managementFailed = true
                logger.error("Settings operation failed: \(error.localizedDescription)")
            }
        }
    }

}

// MARK: - 权限状态枚举

enum FinderExtensionStatus {
    case enabled
    case disabled
    case unknown

    static let enableInstructions = "Enable OneClick under Finder in System Settings > General > Login Items & Extensions."

    static var current: Self {
        FIFinderSyncController.isExtensionEnabled ? .enabled : .disabled
    }

    static func openSystemSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
    }

    var icon: String {
        switch self {
        case .enabled:
            return "checkmark.circle.fill"
        case .disabled:
            return "circle"
        case .unknown:
            return "exclamationmark.triangle"
        }
    }

    var color: Color {
        switch self {
        case .enabled:
            return .green
        case .disabled:
            return .gray
        case .unknown:
            return .yellow
        }
    }

    var description: String {
        switch self {
        case .enabled:
            return AppLocalization.localized("Authorized")
        case .disabled:
            return AppLocalization.localized("Not Authorized")
        case .unknown:
            return AppLocalization.localized("Unknown")
        }
    }
}
