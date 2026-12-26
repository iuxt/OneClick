//
//  SettingsView.swift
//  Cat
//
//  Created by 李旭 on 2024/4/4.
//

import AppKit
import SwiftUI

enum Tabs: String, CaseIterable, Identifiable {
    case general = "Startup & Menu Bar"
    case permissions = "Finder Extension"
    case management = "Settings Management"
    case apps = "Open With"
    case actions = "Common Actions"
    case archives = "Compression"
    case archiveMenu = "Archive Menu"
    case archiveAssociations = "Archive Associations"
    case pgpPreferences = "Signing & Encryption"
    case pgpKeys = "Key Management"
    case pgpAssociations = "PGP File Associations"
    case inputMethods = "Switching Preferences"
    case inputRules = "Application Rules"
    case newFile = "New File"
    case cdirs = "Common Dir"
    case about = "About"

    var id: String { rawValue }
    var titleKey: String { rawValue }

    var showsFinderNotice: Bool {
        switch self {
        case .actions, .apps, .newFile, .cdirs, .archiveMenu, .pgpPreferences: true
        default: false
        }
    }

    var icon: String {
        switch self {
        case .inputMethods: "character.bubble"
        case .inputRules: "app.badge"
        case .general: "power"
        case .permissions: "lock.shield"
        case .management: "externaldrive"
        case .apps: "app.badge"
        case .actions: "bolt"
        case .archives: "archivebox"
        case .archiveMenu: "list.bullet"
        case .archiveAssociations: "doc.zipper"
        case .pgpPreferences: "lock.doc"
        case .pgpKeys: "key"
        case .pgpAssociations: "doc.badge.gearshape"
        case .newFile: "doc.badge.plus"
        case .cdirs: "folder"
        case .about: "info.circle"
        }
    }

    var module: SettingsModule {
        switch self {
        case .actions, .apps, .newFile, .cdirs: .rightClickTools
        case .archives, .archiveMenu, .archiveAssociations: .archives
        case .pgpPreferences, .pgpKeys, .pgpAssociations: .openPGP
        case .inputMethods, .inputRules: .inputMethods
        case .general, .permissions, .management, .about: .general
        }
    }
}

enum SettingsModule: String, CaseIterable, Identifiable {
    case rightClickTools, archives, openPGP, inputMethods, general

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .rightClickTools: "Right-click Tools"
        case .archives: "Archive Tools"
        case .openPGP: "OpenPGP"
        case .inputMethods: "Input Method Switching"
        case .general: "General"
        }
    }

    var color: Color {
        switch self {
        case .rightClickTools: .blue
        case .archives: .orange
        case .openPGP: .teal
        case .inputMethods: .purple
        case .general: .gray
        }
    }

    var tabs: [Tabs] {
        switch self {
        case .rightClickTools: [.actions, .apps, .newFile, .cdirs]
        case .archives: [.archives, .archiveMenu, .archiveAssociations]
        case .openPGP: [.pgpPreferences, .pgpKeys, .pgpAssociations]
        case .inputMethods: [.inputMethods, .inputRules]
        case .general: [.general, .permissions, .management, .about]
        }
    }

    var defaultTab: Tabs { tabs[0] }
}

struct SettingsRemoval: Identifiable {
    let id = UUID()
    let name: String
    let undo: () -> Void
}

@available(macOS 27, *)
struct SettingsView: View {
    @State private var selectedTab: Tabs
    @State private var removal: SettingsRemoval?
    @State private var finderExtensionStatus: FinderExtensionStatus = .unknown
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var updateManager: UpdateManager

    private let decryption: PGPDecryptionWindowPresenter

    init(initialTab: Tabs = .actions, decryption: PGPDecryptionWindowPresenter) {
        self.decryption = decryption
        _selectedTab = State(initialValue: initialTab)
    }

    @ViewBuilder private func page(for tab: Tabs) -> some View {
        switch tab {
        case .inputMethods:
            InputMethodSettingsView(section: .preferences, removal: $removal)
        case .inputRules:
            InputMethodSettingsView(section: .applicationRules, removal: $removal)
        case .general:
            GeneralSettingsTabView(section: .startup)
        case .permissions:
            GeneralSettingsTabView(section: .permissions, finderExtensionStatus: finderExtensionStatus)
        case .management:
            GeneralSettingsTabView(section: .management)
        case .apps:
            AppsSettingsTabView()
        case .actions:
            ActionSettingsTabView()
        case .archives:
            ArchiveSettingsTabView(section: .compression)
        case .archiveMenu:
            ArchiveSettingsTabView(section: .contextMenu)
        case .archiveAssociations:
            ArchiveSettingsTabView(section: .associations)
        case .pgpPreferences:
            PGPSettingsView(decryption: decryption)
        case .pgpKeys:
            PGPKeyManagementView()
        case .pgpAssociations:
            FileAssociationSettingsView(
                title: "PGP Formats",
                footer: "Double-click an associated file in Finder to open the decryption window.",
                formats: FileAssociationFormat.pgp
            )
        case .newFile:
            NewFileSettingsTabView()
        case .cdirs:
            CommonDirsSettingTabView(removal: $removal)
        case .about:
            AboutSettingsTabView(updateManager: updateManager)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 216)
            Divider()
            VStack(spacing: 0) {
                pageHeader
                Divider()
                if finderExtensionStatus == .disabled && selectedTab.showsFinderNotice {
                    finderExtensionNotice
                }
                SettingsPageStack(selection: selectedTab) { tab in
                    if tab == .pgpKeys {
                        page(for: tab)
                            .padding(.horizontal, 24)
                            .padding(.top, 18)
                            .padding(.bottom, 24)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 20) {
                                page(for: tab)
                            }
                            .frame(maxWidth: 780, alignment: .leading)
                            .padding(.horizontal, 24)
                            .padding(.top, 18)
                            .padding(.bottom, 24)
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
                .background(.primary.opacity(0.025))
                .disabled(appState.loadError != nil)
                .overlay {
                    if let error = appState.loadError {
                        ContentUnavailableView {
                            Label(AppLocalization.localized("Settings could not be loaded"), systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(error)
                        } actions: {
                            Button(AppLocalization.localized("Retry")) { appState.refresh() }
                        }
                        .background(.background)
                    }
                }
                if let removal, appState.loadError == nil {
                    Divider()
                    HStack {
                        Text(String(format: AppLocalization.localized("Removed “%@”"), removal.name))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(AppLocalization.localized("Undo"), systemImage: "arrow.uturn.backward") {
                            self.removal = nil
                            removal.undo()
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
                    .task(id: removal.id) {
                        do { try await Task.sleep(for: .seconds(8)) }
                        catch { return }
                        if self.removal?.id == removal.id { self.removal = nil }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
            .buttonStyle(.bordered)
            .toggleStyle(.switch)
            .pickerStyle(.menu)
            .labeledContentStyle(SettingsValueStyle())
        }
        .onChange(of: selectedTab) { removal = nil }
        // The switch can change while this window is visible behind System Settings.
        .task {
            while !Task.isCancelled {
                finderExtensionStatus = .current
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            finderExtensionStatus = .current
        }
        .alert(
            Text(appLocalized: "Settings could not be saved"),
            isPresented: Binding(
                get: { appState.lastSaveError != nil },
                set: { if !$0 { appState.clearSaveError() } }
            )
        ) {
            Button(AppLocalization.localized("OK"), role: .cancel) { appState.clearSaveError() }
        } message: {
            Text(appState.lastSaveError ?? "")
        }
    }

    private var finderExtensionNotice: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(appLocalized: "The Finder extension is off")
                    .fontWeight(.semibold)
                Text(appLocalized: FinderExtensionStatus.enableInstructions)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(AppLocalization.localized("Open System Settings"), action: FinderExtensionStatus.openSystemSettings)
        }
        .padding(12)
        .background(.orange.opacity(0.09), in: .rect(cornerRadius: 8))
        .frame(maxWidth: 780)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image("Logo")
                    .resizable().scaledToFit()
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                Text(appLocalized: "Settings")
                    .font(.system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(SettingsModule.allCases) { module in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(appLocalized: module.titleKey)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 9)
                                .padding(.bottom, 2)
                                .accessibilityAddTraits(.isHeader)

                            ForEach(module.tabs) { tab in
                                SettingsNavigationButton(isSelected: selectedTab == tab, color: module.color) {
                                    selectedTab = tab
                                } label: {
                                    HStack(spacing: 9) {
                                        Image(systemName: tab.icon)
                                            .foregroundStyle(module.color)
                                            .frame(width: 18)
                                            .accessibilityHidden(true)
                                        Text(appLocalized: tab.titleKey)
                                            .fontWeight(selectedTab == tab ? .semibold : .regular)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
            .defaultScrollAnchor(.top)
        }
        .background(.regularMaterial)
    }

    private var pageHeader: some View {
        HStack(spacing: 13) {
            CatHeaderIcon(symbol: selectedTab.icon, color: selectedTab.module.color, size: 36)
            Text(appLocalized: selectedTab.titleKey)
                .font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: 780, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity)
    }
}

private struct SettingsNavigationButton<Label: View>: View {
    let isSelected: Bool
    let color: Color
    let action: () -> Void
    @ViewBuilder var label: () -> Label
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? color.opacity(0.16) : Color.primary.opacity(isHovering ? 0.05 : 0))
        }
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview {
    SettingsView(decryption: PGPDecryptionWindowPresenter())
        .environmentObject(AppState())
        .environmentObject(InputMethodService())
        .environmentObject(UpdateManager())
        .frame(width: 960, height: 700)
}
