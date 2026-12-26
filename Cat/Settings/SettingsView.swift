//
//  SettingsView.swift
//  Cat
//
//  Created by 李旭 on 2024/4/4.
//

import AppKit
import SwiftUI

enum Tabs: String, CaseIterable, Identifiable {
    case general = "Startup & Finder"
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

    @MainActor func matches(_ search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        if self == .archiveAssociations || self == .pgpAssociations {
            let formats = self == .archiveAssociations ? FileAssociationFormat.archives : FileAssociationFormat.pgp
            if formats.contains(where: { $0.id.localizedStandardContains(query) }) { return true }
        }
        let keywords: [String] = switch self {
        case .general: ["Startup & Menu Bar", "Finder Extension", "Launch at login", "Show icon in menu bar"]
        case .management: ["Backup", "Export Settings", "Import Settings", "Logs", "Reset All Settings…"]
        case .actions: RCAction.all.filter { !$0.isArchive && $0.id != RCAction.pgpEncryptID }.map(\.name)
        case .archiveMenu: RCAction.all.filter(\.isArchive).map(\.name)
        case .archives: ["Compression Level", "Compression CPU Threads", "Exclude Files", "Archive Format"]
        case .apps: ["Add App", "Toolbar", "Context Menu", "Icon Style"]
        case .newFile: ["File Types", "Choose Template File", "Default Open App"]
        case .cdirs: ["Add Folder", "Enable common folders"]
        case .inputMethods: ["Default Input Method", "Remember input method for each application"]
        case .inputRules: ["Add Application…"]
        case .archiveAssociations, .pgpAssociations: ["File Associations"]
        case .pgpKeys: ["Import Keys…", "New Key Pair…", "Export Public Key…"]
        case .pgpPreferences: ["PGP Encryption", "PGP Decryption", "Signature Verification", "Keyring Directory"]
        case .about: ["Check for Updates"]
        }
        return ([titleKey, module.titleKey] + keywords).contains { key in
            key.localizedStandardContains(query) || AppLocalization.localized(key).localizedStandardContains(query)
        }
    }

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
        case .general, .management, .about: .general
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
        case .general: [.general, .management, .about]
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
    @State private var visibility: NavigationSplitViewVisibility = .all
    @State private var search = ""
    @FocusState private var searchFocused: Bool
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
            GeneralSettingsTabView(section: .startup, finderExtensionStatus: finderExtensionStatus)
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
        NavigationSplitView(columnVisibility: $visibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 300)
        } detail: {
            VStack(spacing: 0) {
                SettingsPageStack(selection: selectedTab) { tab in
                    if tab == .pgpKeys {
                        page(for: tab)
                            .padding(.horizontal, 24)
                            .padding(.top, 18)
                            .padding(.bottom, 24)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 20) {
                                if finderExtensionStatus == .disabled && tab.showsFinderNotice {
                                    finderExtensionNotice
                                }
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
            .navigationTitle(Text(appLocalized: selectedTab.titleKey))
            .buttonStyle(.automatic)
            .toggleStyle(.switch)
            .pickerStyle(.menu)
            .labeledContentStyle(SettingsValueStyle())
        }
        .navigationSplitViewStyle(.balanced)
        .onKeyPress(keys: ["f"], phases: .down) { event in
            guard event.modifiers == .command else { return .ignored }
            visibility = .all
            searchFocused = true
            return .handled
        }
        .onSubmit(of: .search) { submitSearch() }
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
        .frame(maxWidth: .infinity)
    }

    private var matchingTabs: [Tabs] {
        SettingsModule.allCases.flatMap(\.tabs).filter { $0.matches(search) }
    }

    private func submitSearch() {
        guard !search.isEmpty, let first = matchingTabs.first else { return }
        selectedTab = first
    }

    private var sidebar: some View {
        let matches = matchingTabs
        let modules = Set(matches.map(\.module))
        // Filtering can remove the current row. Keep its detail alive until a new selection.
        let selection = Binding<Tabs?>(
            get: { matches.contains(selectedTab) ? selectedTab : nil },
            set: { if let tab = $0 { selectedTab = tab } }
        )
        return List(selection: selection) {
            ForEach(SettingsModule.allCases.filter { modules.contains($0) }) { module in
                Section {
                    ForEach(matches.filter { $0.module == module }) { tab in
                        Label {
                            Text(appLocalized: tab.titleKey)
                                .lineLimit(2)
                        } icon: {
                            Image(systemName: tab.icon)
                                .foregroundStyle(module.color)
                        }
                        .tag(tab)
                    }
                } header: {
                    Text(appLocalized: module.titleKey)
                }
            }
        }
        // Replace the section hierarchy as a unit when a query adds or removes
        // groups. This keeps AppKit from changing selection during a row update.
        .id(modules)
        .listStyle(.sidebar)
        .accessibilityLabel(AppLocalization.localized("Settings"))
        .overlay {
            if matches.isEmpty {
                Text(appLocalized: "No matching items").foregroundStyle(.secondary)
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: Text(appLocalized: "Search Settings"))
        .searchFocused($searchFocused)
    }
}

#Preview {
    SettingsView(decryption: PGPDecryptionWindowPresenter())
        .environmentObject(AppState())
        .environmentObject(InputMethodService())
        .environmentObject(UpdateManager())
        .frame(width: 960, height: 700)
}
