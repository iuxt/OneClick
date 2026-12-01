import AppKit
import SwiftUI

@MainActor
final class PGPDecryptionWindowPresenter: NSObject, NSWindowDelegate {
    static let shared = PGPDecryptionWindowPresenter()
    private var windows: Set<NSWindow> = []

    func open(_ files: [URL]) {
        var seen = Set<URL>()
        let files = files.map(\.standardizedFileURL).filter { seen.insert($0).inserted }
        let window = NSWindow()
        window.contentViewController = NSHostingController(rootView: PGPDecryptionView(files: files) { [weak window] in
            window?.close()
        })
        window.isReleasedWhenClosed = false
        window.title = AppLocalization.localized("PGP Decryption")
        window.styleMask = [.titled, .closable, .resizable]
        window.applyOneClickChrome()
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
    let files: [URL]
    let close: () -> Void
    @State private var results: [URL: PGPDecryptionResult] = [:]
    @State private var errors: [URL: String] = [:]
    @State private var workingOn: URL?
    @State private var task: Task<Void, Never>?

    private var outputs: [URL] { files.compactMap { results[$0]?.output } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            OneClickPanel {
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
                if !outputs.isEmpty {
                    Button(AppLocalization.localized("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
                }
                Button(AppLocalization.localized(task == nil ? "Done" : "Cancel"), action: close)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .onAppear { start(files) }
        .onDisappear { task?.cancel() }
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
            } else if let result = results[file] {
                PGPDecryptionFileDetails(result: result, busy: task != nil) { password in
                    start([file], passphrase: password)
                }
            } else if let error = errors[file] {
                Text(appLocalized: "Could not decrypt the file.").fontWeight(.medium)
                Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                Button(AppLocalization.localized("Retry")) { start([file]) }.disabled(task != nil)
            }
        }
    }

    private func start(_ files: [URL], passphrase: String? = nil) {
        guard task == nil else { return }
        task = Task {
            for file in files {
                workingOn = file
                do {
                    let result = try await PGPService.decrypt(file, passphrase: passphrase)
                    results[file] = result
                    errors[file] = nil
                } catch is CancellationError {
                    break
                } catch {
                    results[file] = nil
                    errors[file] = error.localizedDescription
                }
            }
            workingOn = nil
            task = nil
        }
    }
}

private struct PGPDecryptionFileDetails: View {
    let result: PGPDecryptionResult
    let busy: Bool
    let retry: (String?) -> Void
    @State private var passphrase = ""

    private var report: PGPDecryptionReport { result.report }
    private var failureMessage: String {
        if report.integrityFailed { return "The encrypted data failed its integrity check." }
        if report.invalidData || !report.hasEncryptedData { return "The file does not contain readable OpenPGP encrypted data." }
        if report.needsPassphrase { return "A correct passphrase is required to decrypt this file." }
        if report.missingSecretKey { return "The matching private key is unavailable in the OneClick keyring." }
        return "Could not decrypt the file."
    }

    var body: some View {
        if let output = result.output {
            Label(output.lastPathComponent, systemImage: "checkmark.circle")
                .help(output.path)
                .textSelection(.enabled)
        } else {
            Text(appLocalized: failureMessage).fontWeight(.medium)
            if !report.recipientIDs.isEmpty {
                Text(appLocalized: "Recipient Keys").font(.subheadline.weight(.semibold))
                ForEach(report.recipientIDs.sorted(), id: \.self) { id in
                    if id.allSatisfy({ $0 == "0" }) {
                        Text(appLocalized: "Hidden recipient").foregroundStyle(.secondary)
                    } else {
                        Text(result.recipientNames[id].map { "\($0) (\(id))" } ?? id)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            if report.signatures.isEmpty, report.hasEncryptedData {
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
                    if signature.status == "valid" {
                        Label(AppLocalization.localized(signature.statusKey), systemImage: "checkmark.circle.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.green)
                    } else {
                        Text(appLocalized: signature.statusKey).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }

        if result.output == nil {
            if !result.diagnostics.isEmpty {
                DisclosureGroup(AppLocalization.localized("OpenPGP Details")) {
                    Text(result.diagnostics)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.top, 4)
                }
            }
            if !report.integrityFailed && report.needsPassphrase {
                HStack {
                    SecureField(AppLocalization.localized("Passphrase"), text: $passphrase)
                        .onSubmit { if !busy && PGPService.acceptsDecryptionPassphrase(passphrase) { retry(passphrase) } }
                    Button(AppLocalization.localized("Decrypt")) { retry(passphrase) }
                        .disabled(!PGPService.acceptsDecryptionPassphrase(passphrase))
                }
                .disabled(busy)
            } else {
                Button(AppLocalization.localized("Retry")) { retry(nil) }.disabled(busy)
            }
        }
    }
}
