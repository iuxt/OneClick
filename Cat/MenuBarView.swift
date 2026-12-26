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
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var state: AppState
    @ObservedObject private var inputMethods: InputMethodService
    @State private var finderStatus: FinderExtensionStatus = .unknown
    private let runtime: RCRuntime

    init(runtime: RCRuntime) {
        self.runtime = runtime
        state = runtime.state
        inputMethods = runtime.inputMethods
    }

    var body: some View {
        VStack(spacing: 6) {
            header
            Divider()
            VStack(spacing: 1) {
                ForEach(FileTool.allCases, id: \.self) { tool in
                    Button {
                        dismiss()
                        Task { await runtime.run(tool) }
                    } label: {
                        HStack(spacing: 10) {
                            CatHeaderIcon(symbol: tool.icon, color: tool.color, size: 26)
                            Text(tool.title)
                            Spacer(minLength: 0)
                            if tool == .openArchive {
                                Text(verbatim: "⌘O").foregroundStyle(.secondary).accessibilityHidden(true)
                            }
                        }
                    }
                    .buttonStyle(ToolButtonStyle())
                    .keyboardShortcut(tool == .openArchive ? KeyboardShortcut("o") : nil)
                }
                if state.showCommonDirs && !state.cdirs.isEmpty {
                    folders
                }
            }
            Divider()
            HStack(spacing: 10) {
                CatHeaderIcon(symbol: "character.bubble", color: .purple, size: 26)
                SettingsSwitch("Automatically switch input methods", isOn: $inputMethods.isEnabled)
                    .toggleStyle(.switch)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            Divider()
            footer
        }
        .padding(8)
        .frame(width: 320)
        .background(.regularMaterial)
        .onAppear { finderStatus = .current }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            finderStatus = .current
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image("Logo")
                .resizable().scaledToFit()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            Text(verbatim: "Cat").font(.headline)
            Spacer(minLength: 4)
            Group {
                switch finderStatus {
                case .enabled:
                    Label {
                        Text(appLocalized: "Finder Extension Enabled").foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                case .disabled:
                    Button {
                        dismiss()
                        FinderExtensionStatus.openSystemSettings()
                    } label: {
                        Label(AppLocalization.localized("Enable Finder Extension…"), systemImage: "arrow.up.forward.square")
                    }
                    .buttonStyle(.link)
                    .help(AppLocalization.localized(FinderExtensionStatus.enableInstructions))
                case .unknown:
                    EmptyView()
                }
            }
            .font(.callout)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var folders: some View {
        Menu {
            ForEach(state.cdirs, id: \.id) { folder in
                Button {
                    dismiss()
                    Task { await runtime.actions.openCommonDirs(target: [folder.url.path]) }
                } label: {
                    Label(folder.displayName, systemImage: folder.icon.isEmpty ? "folder" : folder.icon)
                }
                .help(folder.url.path)
            }
        } label: {
            HStack(spacing: 10) {
                CatHeaderIcon(symbol: "folder", color: .blue, size: 26)
                Text(appLocalized: "Common Dir")
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
        }
        .menuStyle(.button)
        .buttonStyle(ToolButtonStyle())
        .menuIndicator(.hidden)
    }

    private var footer: some View {
        HStack {
            Button {
                dismiss()
                showSettingsWindow(openWindow: openWindow)
            } label: {
                Label(AppLocalization.localized("Settings"), systemImage: "gearshape")
            }
            .keyboardShortcut(",")

            Spacer()

            Button {
                dismiss()
                runtime.connection.sendQuit()
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    NSApp.terminate(nil)
                }
            } label: {
                Label(AppLocalization.localized("Quit"), systemImage: "power")
            }
            .keyboardShortcut("q")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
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

    var color: Color {
        switch self {
        case .openArchive, .compress: .orange
        case .checksums: .blue
        case .encrypt, .decrypt, .verify: .teal
        }
    }
}

private struct ToolButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.06 : 0),
                        in: .rect(cornerRadius: 8))
            .contentShape(.rect)
            .onHover { hovering = $0 }
    }
}

#Preview {
    MenuBarView(runtime: RCRuntime())
}
