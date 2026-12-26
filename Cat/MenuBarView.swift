//
//  MenuBarView.swift
//  Cat
//
//  Created by 李旭 on 2024/4/4.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Open settings window

/// Brings the settings window forward. Cat is an LSUIElement app, so it
/// must activate itself explicitly after opening the window.
@MainActor
func showSettingsWindow(openWindow: OpenWindowAction) {
    openWindow(id: Constants.settingsWindowID)

    if let existingWindow = NSApplication.shared.windows.first(where: {
        $0.identifier?.rawValue == Constants.settingsWindowID
    }) {
        existingWindow.makeKeyAndOrderFront(nil)
    }
    NSApplication.shared.activate(ignoringOtherApps: true)
}

/// Owned by the settings Scene, so hiding the menu bar icon or closing the last
/// window never removes the receiver for a manual launch/reopen request.
@MainActor
final class SettingsWindowRequests: ObservableObject {
    @Published private(set) var generation = 0
    private var subscription: AnyCancellable?

    init(center: NotificationCenter = .default) {
        subscription = center.publisher(for: .openSettingsRequested)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.generation += 1
                }
            }
    }
}

struct CatMenuBarLabel: View {
    var body: some View {
        Image("MenuBar")
            .resizable()
            .scaledToFit()
            .frame(width: 20, height: 20)
            .accessibilityLabel("Cat")
    }
}

struct MenuBarView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var state: AppState
    @ObservedObject private var inputMethods: InputMethodService
    @State private var finderStatus: FinderExtensionStatus = .current
    private let runtime: RCRuntime

    init(runtime: RCRuntime) {
        self.runtime = runtime
        state = runtime.state
        inputMethods = runtime.inputMethods
    }

    var body: some View {
        Group {
            switch finderStatus {
            case .enabled:
                Label(AppLocalization.localized("Finder Extension Enabled"), systemImage: "checkmark.circle")
                    .disabled(true)
            case .disabled:
                Button(AppLocalization.localized("Enable Finder Extension…"), systemImage: "arrow.up.forward.square") {
                    FinderExtensionStatus.openSystemSettings()
                }
                .help(AppLocalization.localized(FinderExtensionStatus.enableInstructions))
            case .unknown:
                EmptyView()
            }
        }
        .onAppear { finderStatus = .current }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            finderStatus = .current
        }
        Divider()
        ForEach(FileTool.allCases, id: \.self) { tool in
            if tool == .encrypt { Divider() }
            Button(tool.title, systemImage: tool.icon) {
                Task { await runtime.run(tool) }
            }
            .keyboardShortcut(tool == .openArchive ? KeyboardShortcut("o") : nil)
        }
        Divider()
        let folders = state.folderMenuItems
        if !folders.isEmpty {
            Menu(AppLocalization.localized("Common Dir"), systemImage: "folder") {
                ForEach(folders, id: \.id) { folder in
                    Button(folder.name, systemImage: folder.icon.isEmpty ? "folder" : folder.icon) {
                        guard let path = folder.url else { return }
                        Task { await runtime.actions.openCommonDirs(target: [path]) }
                    }
                    .help(folder.url ?? folder.name)
                }
            }
        }
        Toggle(AppLocalization.localized("Automatically switch input methods"), isOn: $inputMethods.isEnabled)
        Divider()
        Button(AppLocalization.localized("Settings…"), systemImage: "gearshape") {
            showSettingsWindow(openWindow: openWindow)
        }
        .keyboardShortcut(",")
        Button(AppLocalization.localized("Quit"), systemImage: "power") {
            runtime.connection.sendQuit()
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                NSApp.terminate(nil)
            }
        }
        .keyboardShortcut("q")
    }
}

private extension FileTool {
    var icon: String {
        switch self {
        case .openArchive: "archivebox"
        case .compress: "doc.zipper"
        case .checksums: "number"
        case .encrypt: "lock.doc"
        case .verify: "signature"
        case .decrypt: "lock.open"
        }
    }
}
