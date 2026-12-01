import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PGPKeyManagementView: View {
    private enum KeyFilter: String, CaseIterable {
        case all = "All Keys"
        case secret = "Keys With a Private Key"
        case publicOnly = "Public Keys Only"
    }

    @Environment(\.isSettingsPageActive) private var isActive
    @State private var keys: [PGPKey] = []
    @State private var search = ""
    @State private var filter = KeyFilter.all
    @State private var selection: PGPKey.ID?
    @State private var details: PGPKey?
    @State private var keyToDelete: PGPKey?
    @State private var importing = false
    @State private var generating = false
    @State private var busy = false
    @State private var loadError: String?
    @State private var operationError: String?
    @State private var feedback: String?

    private var filteredKeys: [PGPKey] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let hexQuery = query.filter { !$0.isWhitespace }
        return keys.filter { key in
            guard filter == .all || key.hasSecret == (filter == .secret) else { return false }
            return query.isEmpty || key.fingerprint.localizedCaseInsensitiveContains(hexQuery)
                || key.keyID.localizedCaseInsensitiveContains(hexQuery)
                || key.identities.contains { $0.value.localizedStandardContains(query) }
        }
    }

    private var selectedKey: PGPKey? { filteredKeys.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            toolbar
            searchBar
            keyTable
            if let loadError {
                Label(loadError, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let feedback {
                Label(feedback, systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: isActive, initial: true) { if isActive { refresh() } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files): importFiles(files)
            case .failure(let error): operationError = error.localizedDescription
            }
        }
        .sheet(isPresented: $generating) {
            GeneratePGPKeySheet { fingerprint in
                search = ""
                filter = .all
                feedback = AppLocalization.localized("PGP key pair generated.")
                refresh(selecting: fingerprint)
            }
        }
        .sheet(item: $details) { PGPKeyDetailsSheet(key: $0) }
        .alert(Text(appLocalized: "Confirm PGP Key Deletion"), isPresented: Binding(
            get: { keyToDelete != nil },
            set: { if !$0 { keyToDelete = nil } }
        ), presenting: keyToDelete) { key in
            Button(AppLocalization.localized("Cancel"), role: .cancel) {}
            Button(AppLocalization.localized("Delete"), role: .destructive) { deleteKey(key) }
        } message: { key in
            let message = key.hasSecret
                ? "Delete the public and private key for %@ (%@)? Keep a backup of the private key to decrypt files encrypted with this key."
                : "Delete the public key for %@ (%@)?"
            Text(String(format: AppLocalization.localized(message), key.name, key.keyID))
        }
        .alert(Text(appLocalized: "The PGP operation failed."), isPresented: Binding(
            get: { operationError != nil },
            set: { if !$0 { operationError = nil } }
        )) {
            Button(AppLocalization.localized("OK"), role: .cancel) { operationError = nil }
        } message: {
            Text(operationError ?? "")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button(AppLocalization.localized("New Key Pair…"), systemImage: "plus") {
                generating = true
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)
            Button(AppLocalization.localized("Import Keys…"), systemImage: "square.and.arrow.down") {
                importing = true
            }
            .disabled(busy)
            Spacer(minLength: 4)
            if busy {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(AppLocalization.localized("Working…"))
            }
            Menu {
                if let key = selectedKey { keyActions(for: key) }
            } label: {
                Label(AppLocalization.localized("Key Actions"), systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .disabled(busy || selectedKey == nil)
            Button {
                refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help(AppLocalization.localized("Refresh"))
            .accessibilityLabel(AppLocalization.localized("Refresh"))
            .disabled(busy)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            TextField(AppLocalization.localized("Search by name, email, key ID, or fingerprint"), text: $search)
                .textFieldStyle(.roundedBorder)
            Picker(AppLocalization.localized("Key Type"), selection: $filter) {
                ForEach(KeyFilter.allCases, id: \.self) { Text(appLocalized: $0.rawValue).tag($0) }
            }
            .labelsHidden()
        }
        .disabled(keys.isEmpty)
    }

    private var keyTable: some View {
        let rows = filteredKeys
        return Table(rows, selection: $selection) {
            TableColumn(AppLocalization.localized("Name")) { key in
                Label(key.name, systemImage: key.hasSecret ? "key.fill" : "key")
                    .lineLimit(1)
                    .help(key.name)
            }
            .width(min: 80, ideal: 88)
            TableColumn(AppLocalization.localized("Email")) { key in
                Text(key.email.isEmpty ? "—" : key.email).lineLimit(1).help(key.email)
            }
            .width(min: 90, ideal: 100)
            TableColumn(AppLocalization.localized("Status")) { key in
                Text(appLocalized: key.statusKey)
                    .foregroundStyle(key.validity != "valid" ? Color.red : Color.secondary)
            }
            .width(min: 55, ideal: 60)
            TableColumn(AppLocalization.localized("Valid From")) { key in
                dateCell(key.created)
            }
            .width(min: 65, ideal: 68)
            TableColumn(AppLocalization.localized("Expires")) { key in
                dateCell(key.expires, fallback: "Never")
            }
            .width(min: 65, ideal: 68)
            TableColumn(AppLocalization.localized("Key ID")) { key in
                Text(key.keyID).font(.system(.caption, design: .monospaced)).lineLimit(1).help(key.fingerprint)
            }
            .width(min: 100, ideal: 104)
        }
        .contextMenu(forSelectionType: PGPKey.ID.self) { selection in
            if !busy, let id = selection.first, let key = rows.first(where: { $0.id == id }) {
                keyActions(for: key)
            }
        } primaryAction: { selection in
            if !busy, let id = selection.first { details = rows.first { $0.id == id } }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            if rows.isEmpty && !busy && loadError == nil {
                SettingsEmptyState(title: keys.isEmpty ? "No OpenPGP Keys" : "No Matching Keys", symbol: "key")
            }
        }
    }

    private func dateCell(_ date: Date?, fallback: String? = nil) -> some View {
        let value = date?.formatted(date: .numeric, time: .omitted) ?? fallback.map(AppLocalization.localized) ?? "—"
        return Text(value)
            .font(.caption)
            .lineLimit(1)
            .monospacedDigit()
            .help(value)
    }

    @ViewBuilder private func keyActions(for key: PGPKey) -> some View {
        Button(AppLocalization.localized("Key Details")) { details = key }
        Button(AppLocalization.localized("Copy Fingerprint")) { copyPGPFingerprint(key.fingerprint) }
        Button(AppLocalization.localized("Export Public Key…")) { exportKey(key) }
        Divider()
        Button(AppLocalization.localized("Delete PGP Key…"), role: .destructive) { keyToDelete = key }
    }

    private func refresh(selecting fingerprint: String? = nil) {
        guard !busy else { return }
        busy = true
        Task {
            await reloadKeys()
            if let fingerprint, keys.contains(where: { $0.id == fingerprint }) { selection = fingerprint }
            busy = false
        }
    }

    private func reloadKeys() async {
        loadError = nil
        do {
            keys = try await PGPService.keys()
            if let selection, !keys.contains(where: { $0.id == selection }) { self.selection = nil }
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func importFiles(_ files: [URL]) {
        guard !busy, !files.isEmpty else { return }
        busy = true
        feedback = nil
        Task {
            var accepted = 0
            var failures: [String] = []
            for file in files {
                do {
                    try await PGPService.importKeys(from: file)
                    accepted += 1
                } catch {
                    failures.append(file.lastPathComponent + "\n" + error.localizedDescription)
                }
            }
            await reloadKeys()
            if accepted > 0 {
                feedback = String(format: AppLocalization.localized("Processed %lld key files."), Int64(accepted))
            }
            if !failures.isEmpty { operationError = failures.joined(separator: "\n\n") }
            busy = false
        }
    }

    private func exportKey(_ key: PGPKey) {
        guard !busy else { return }
        let panel = NSSavePanel()
        panel.title = AppLocalization.localized("Export Public Key…")
        panel.allowedContentTypes = [UTType(filenameExtension: "asc") ?? .plainText]
        panel.nameFieldStringValue = key.keyID + ".asc"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        busy = true
        feedback = nil
        Task {
            defer { busy = false }
            do {
                try await PGPService.exportPublicKey(key.fingerprint, to: destination)
                feedback = AppLocalization.localized("Public key exported.")
            } catch {
                operationError = error.localizedDescription
            }
        }
    }

    private func deleteKey(_ key: PGPKey) {
        guard !busy else { return }
        busy = true
        feedback = nil
        Task {
            defer { busy = false }
            do {
                try await PGPService.deleteKey(key.fingerprint)
                feedback = AppLocalization.localized("PGP key deleted.")
            } catch {
                operationError = error.localizedDescription
            }
            await reloadKeys()
        }
    }
}

private struct PGPKeyDetailsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let key: PGPKey

    var body: some View {
        SettingsSheet(title: "Key Details", subtitle: key.name) {
            SettingsEditor {
                SettingsSection {
                    SettingsRow {
                        LabeledContent(AppLocalization.localized("Fingerprint")) {
                            Text(key.fingerprint)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    SettingsRow {
                        LabeledContent(AppLocalization.localized("Key Type")) {
                            Text(appLocalized: key.hasSecret ? "Public and Private Key" : "Public Key")
                        }
                    }
                    SettingsRow {
                        LabeledContent(AppLocalization.localized("Status")) {
                            Text(appLocalized: key.statusKey)
                        }
                    }
                }
                if !key.identities.isEmpty {
                    SettingsSection("User IDs") {
                        ForEach(key.identities.indices, id: \.self) { index in
                            SettingsRow { Text(key.identities[index].value).textSelection(.enabled) }
                        }
                    }
                }
            }
        } footer: {
            Button(AppLocalization.localized("Copy Fingerprint")) { copyPGPFingerprint(key.fingerprint) }
            Spacer()
            Button(AppLocalization.localized("Done")) { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 620, height: 365)
    }
}

private func copyPGPFingerprint(_ fingerprint: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(fingerprint, forType: .string)
}
