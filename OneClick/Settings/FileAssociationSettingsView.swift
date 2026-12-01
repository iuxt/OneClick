import AppKit
import CoreServices
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct FileAssociationFormat: Identifiable, Sendable {
    let id: String
    let typeID: String
    var filenameExtensions: Set<String> = []
    static let archives: [Self] = [
        Self(id: "ZIP", typeID: "public.zip-archive"),
        Self(id: "7Z", typeID: "org.7-zip.7-zip-archive"),
        Self(id: "RAR", typeID: "com.rarlab.rar-archive"),
        Self(id: "TAR", typeID: "public.tar-archive"),
        Self(id: "TGZ", typeID: "org.gnu.gnu-zip-tar-archive"),
    ]
    static let pgp: [Self] = [
        Self(id: ".pgp, .gpg", typeID: PGPEncryptedFile.typeID, filenameExtensions: PGPEncryptedFile.extensions)
    ]

    var contentTypes: Set<UTType> {
        guard let declared = UTType(typeID) else { return [] }
        guard !filenameExtensions.isEmpty else { return [declared] }
        return Set(filenameExtensions.map { ext in
            if let type = UTType(filenameExtension: ext), !type.isDynamic { return type }
            return declared
        })
    }

    @concurrent
    static func associatedFormats(_ formats: [Self], bundleID: String) async -> Set<String> {
        Set(formats.filter { format in
            let types = format.contentTypes
            return !types.isEmpty && types.allSatisfy { type in
                guard let handler = LSCopyDefaultRoleHandlerForContentType(type.identifier as CFString, .viewer)?.takeRetainedValue() else { return false }
                return (handler as String).caseInsensitiveCompare(bundleID) == .orderedSame
            }
        }.map(\.id))
    }
}

@available(macOS 27, *)
struct FileAssociationSettingsView: View {
    let title: String
    let footer: String
    let formats: [FileAssociationFormat]
    @Environment(\.isSettingsPageActive) private var isActive
    @State private var selected: Set<String>
    @State private var associated: Set<String> = []
    @State private var associating = false
    @State private var result: String?

    init(title: String, footer: String, formats: [FileAssociationFormat], initiallySelected: Set<String> = []) {
        self.title = title
        self.footer = footer
        self.formats = formats
        _selected = State(initialValue: initiallySelected)
    }

    var body: some View {
        SettingsSection(title: title, footer: footer) {
            Button(AppLocalization.localized("Associate Selected Formats"), systemImage: "link") { associate() }
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty || associating)
        } content: {
            ForEach(formats) { format in
                SettingsRow {
                    Toggle(format.id, isOn: Binding(
                        get: { selected.contains(format.id) },
                        set: { if $0 { selected.insert(format.id) } else { selected.remove(format.id) } }
                    ))
                    .toggleStyle(.checkbox)
                    .disabled(associating)
                    Spacer()
                    if associated.contains(format.id) {
                        Label(AppLocalization.localized("Associated"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if associating {
                SettingsRow {
                    ProgressView().controlSize(.small)
                    Text(appLocalized: "Working on settings…")
                }
            }
            if let result {
                SettingsRow { Text(result).font(.callout).textSelection(.enabled) }
            }
        }
        .task(id: isActive) {
            if isActive { await refresh() }
        }
    }

    private func refresh() async {
        let formats = await FileAssociationFormat.associatedFormats(formats, bundleID: Bundle.main.bundleIdentifier ?? "")
        guard !Task.isCancelled else { return }
        associated = formats
    }

    private func associate() {
        associating = true
        result = nil
        let selection = selected
        Task {
            var failures: [String] = []
            var updated: Set<String> = []
            for format in formats where selection.contains(format.id) {
                let types = format.contentTypes
                guard !types.isEmpty else { failures.append(format.id); continue }
                var failed = false
                for type in types.sorted(by: { $0.identifier < $1.identifier }) {
                    do {
                        try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type)
                    } catch {
                        failed = true
                        failures.append(format.id + ": " + error.localizedDescription)
                    }
                }
                if !failed { updated.insert(format.id) }
            }
            await refresh()
            // An accepted request is not sufficient: verify the effective handler.
            failures += updated.subtracting(associated).sorted()
            associating = false
            result = failures.isEmpty ? AppLocalization.localized("File associations updated.")
                : AppLocalization.localized("Some file associations could not be updated:") + "\n" + failures.joined(separator: "\n")
        }
    }
}
