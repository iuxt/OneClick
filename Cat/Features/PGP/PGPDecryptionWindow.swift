import AppKit
import SwiftUI

@MainActor
final class PGPDecryptionWindowPresenter: NSObject, NSWindowDelegate {
    private var windows: Set<NSWindow> = []

    func openMessages(_ urls: [URL]) async {
        let grouped = await PGPEncryptedFile.group(urls)
        if let files = grouped[true] { open(files) }
        if let unsupported = grouped[false] {
            let alert = NSAlert()
            alert.messageText = AppLocalization.localized("Choose a regular OpenPGP encrypted file.")
            alert.informativeText = unsupported.map(\.lastPathComponent).joined(separator: "\n")
            alert.runModal()
        }
    }

    func openVerification(_ signature: URL) {
        let window = NSWindow(contentViewController: NSHostingController(rootView: PGPVerificationView(signature: signature)))
        window.title = AppLocalization.localized("Signature Verification")
        window.isReleasedWhenClosed = false
        window.styleMask = [.titled, .closable, .resizable]
        window.applyCatChrome()
        window.setContentSize(NSSize(width: 560, height: 360))
        window.contentMinSize = NSSize(width: 460, height: 320)
        window.center()
        window.delegate = self
        windows.insert(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func open(_ files: [URL]) {
        var seen = Set<URL>()
        let files = files.map(\.standardizedFileURL).filter { seen.insert($0).inserted }
        let window = NSWindow()
        window.contentViewController = NSHostingController(rootView: PGPDecryptionView(files: files) { [weak window] in
            window?.close()
        })
        window.isReleasedWhenClosed = false
        window.title = AppLocalization.localized("PGP Decryption")
        window.styleMask = [.titled, .closable, .resizable]
        window.applyCatChrome()
        window.setContentSize(NSSize(width: 600, height: 380))
        window.minSize = NSSize(width: 480, height: 300)
        window.center()
        window.delegate = self
        windows.insert(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow { windows.remove(window) }
    }
}

private struct PGPDecryptionView: View {
    private enum FileState {
        case details(PGPDecryptionResult, canDecrypt: Bool)
        case error(String)
    }

    let files: [URL]
    let close: () -> Void
    @State private var states: [URL: FileState] = [:]
    @State private var passphrases: [URL: String] = [:]
    @State private var workingOn: URL?
    @State private var decryptionTask: Task<Void, Never>?

    private var isInspecting: Bool { states.count < files.count }
    private var outputs: [URL] {
        files.compactMap { file in
            guard case .details(let result, _) = states[file] else { return nil }
            return result.output
        }
    }

    private var decryptableFiles: [(file: URL, needsPassphrase: Bool)] {
        files.compactMap { file in
            guard case .details(let result, canDecrypt: true) = states[file] else { return nil }
            return (file, result.report.needsPassphrase)
        }
    }

    private var decryptionInputs: [(file: URL, passphrase: String?)] {
        decryptableFiles.compactMap { file, needsPassphrase in
            if !needsPassphrase { return (file, nil) }
            guard let passphrase = passphrases[file], PGPService.acceptsDecryptionPassphrase(passphrase) else { return nil }
            return (file, passphrase)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CatPanel {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(files, id: \.self) { file in
                            if file != files.first { Divider() }
                            fileResult(file)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }
            }
            HStack {
                Spacer()
                Button(AppLocalization.localized("Close"), action: close)
                    .keyboardShortcut(.cancelAction)
                if !decryptableFiles.isEmpty {
                    Button(AppLocalization.localized("Decrypt"), action: decrypt)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isInspecting || decryptionTask != nil || decryptionInputs.isEmpty)
                } else if !outputs.isEmpty {
                    Button(AppLocalization.localized("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
                }
            }
        }
        .padding(18)
        .task { await inspectFiles() }
        .onDisappear { decryptionTask?.cancel() }
    }

    private func fileResult(_ file: URL) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(file.lastPathComponent, systemImage: "lock.doc")
                .font(.headline)
                .help(file.path)
            if workingOn == file {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(appLocalized: "Decrypting…")
                }
            } else {
                switch states[file] {
                case .details(let result, let canDecrypt):
                    PGPDecryptionFileDetails(result: result, canDecrypt: canDecrypt)
                    if canDecrypt, result.report.needsPassphrase {
                        SecureField(AppLocalization.localized("Passphrase"), text: Binding(
                            get: { passphrases[file, default: ""] },
                            set: { passphrases[file] = $0 }
                        ))
                        .disabled(decryptionTask != nil)
                    }
                case .error(let error):
                    Text(appLocalized: "Could not decrypt the file.").fontWeight(.medium)
                    Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                case nil:
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(appLocalized: "Checking OpenPGP file…")
                    }
                }
            }
        }
    }

    private func inspectFiles() async {
        for file in files where states[file] == nil {
            do {
                let result = try await PGPService.inspectEncryptedFile(file)
                states[file] = .details(result, canDecrypt: result.report.canAttemptDecryption)
            } catch is CancellationError {
                return
            } catch {
                states[file] = .error(error.localizedDescription)
            }
        }
    }

    private func decrypt() {
        let inputs = decryptionInputs
        guard !isInspecting, decryptionTask == nil, !inputs.isEmpty else { return }
        decryptionTask = Task {
            defer {
                workingOn = nil
                decryptionTask = nil
            }
            for (file, passphrase) in inputs {
                workingOn = file
                passphrases.removeValue(forKey: file)
                do {
                    let result = try await PGPService.decrypt(file, passphrase: passphrase)
                    let canRetry = result.output == nil && result.report.canAttemptDecryption && result.report.needsPassphrase
                    states[file] = .details(result, canDecrypt: canRetry)
                } catch is CancellationError {
                    break
                } catch {
                    states[file] = .error(error.localizedDescription)
                }
            }
        }
    }
}

private struct PGPDecryptionFileDetails: View {
    let result: PGPDecryptionResult
    let canDecrypt: Bool

    private var report: PGPDecryptionReport { result.report }
    private var failureMessage: String {
        if report.integrityFailed { return "The encrypted data failed its integrity check." }
        if report.invalidData || !report.hasEncryptedData { return "The file does not contain readable OpenPGP encrypted data." }
        if report.needsPassphrase { return "A correct passphrase is required to decrypt this file." }
        if report.missingSecretKey { return "The matching private key is unavailable in the Cat keyring." }
        return "Could not decrypt the file."
    }

    var body: some View {
        let signaturesVerified = result.output != nil && !report.signatures.isEmpty
            && report.signatures.allSatisfy { $0.status == "valid" }

        if signaturesVerified {
            signatureVerifiedNotice
        }

        if let output = result.output {
            Label(output.lastPathComponent, systemImage: "checkmark.circle")
                .help(output.path)
                .textSelection(.enabled)
        } else {
            if !canDecrypt || report.needsPassphrase {
                Text(appLocalized: failureMessage).fontWeight(.medium)
            }
            if !report.recipientIDs.isEmpty {
                recipientList
            }
            if !canDecrypt, report.signatures.isEmpty, report.hasEncryptedData, !report.invalidData {
                Text(appLocalized: "Sender identity is unavailable. OpenPGP encryption alone records the recipients.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }

        if !report.signatures.isEmpty {
            Text(appLocalized: "Signatures").font(.subheadline.weight(.semibold))
            ForEach(Array(report.signatures.enumerated()), id: \.offset) { _, signature in
                VStack(alignment: .leading, spacing: 3) {
                    if let identity = signature.identity { Text(identity).textSelection(.enabled) }
                    Text(signature.fingerprint ?? signature.keyID)
                        .font(.caption.monospaced()).textSelection(.enabled)
                    if !signaturesVerified {
                        if signature.status == "valid" {
                            Label(AppLocalization.localized("Signature verification passed"), systemImage: "checkmark.circle.fill")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.green)
                        } else {
                            Text(appLocalized: signature.statusKey).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }

        if result.output == nil, !result.diagnostics.isEmpty {
            DisclosureGroup(AppLocalization.localized("OpenPGP Details")) {
                Text(result.diagnostics)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.top, 4)
            }
        }
    }

    private var signatureVerifiedNotice: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text(appLocalized: "Signature verification passed")
                .font(.headline)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.green.opacity(0.12), in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.green.opacity(0.28))
                .allowsHitTesting(false)
        }
    }

    private var recipientList: some View {
        CatPanel {
            VStack(spacing: 0) {
                recipientColumns(
                    Text(appLocalized: "Recipient Keys").accessibilityAddTraits(.isHeader),
                    keyID: Text(appLocalized: "Key ID").foregroundStyle(.secondary)
                )
                .font(.caption.weight(.semibold))
                .background(Color.primary.opacity(0.05))

                ForEach(report.recipientIDs.sorted(), id: \.self) { id in
                    Divider()
                    recipientRow(id)
                }
            }
        }
    }

    private func recipientRow(_ id: String) -> some View {
        let isHidden = id.allSatisfy { $0 == "0" }
        let name = isHidden ? nil : result.recipientNames[id]
        let placeholder = isHidden ? "Hidden recipient" : "Unknown recipient"

        return recipientColumns(
            Text(name ?? AppLocalization.localized(placeholder))
                .foregroundStyle(name == nil ? .secondary : .primary)
                .textSelection(.enabled)
                .help(name ?? ""),
            keyID: Text(isHidden ? "—" : id)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        )
        .font(.callout)
    }

    private func recipientColumns(_ recipient: some View, keyID: some View) -> some View {
        HStack(spacing: 12) {
            recipient
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            keyID
                .frame(width: 132, alignment: .leading)
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
    }
}
