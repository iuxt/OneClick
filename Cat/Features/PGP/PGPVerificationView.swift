import AppKit
import SwiftUI

nonisolated extension PGPService {
    @concurrent
    static func verify(signature: URL, original: URL, home: URL = keyringHome) async throws -> [PGPDecryptionReport.Signature] {
        var request = PGPEngine.Request(operation: "verify", home: home.path)
        request.input = original.path
        request.signature = signature.path
        let response = try await PGPEngine.run(request)
        guard let signatures = response.report?.signatures, !signatures.isEmpty else {
            throw PGPError.failed(AppLocalization.localized("Signature could not be verified"))
        }
        return signatures
    }
}

struct PGPVerificationView: View {
    let signature: URL
    @State private var original: URL?
    @State private var results: [PGPDecryptionReport.Signature] = []
    @State private var error: String?
    @State private var running = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text(appLocalized: "Detached Signature")
                    path(signature)
                }
                GridRow {
                    Text(appLocalized: "Original File")
                    if let original { path(original) } else { Text("—").foregroundStyle(.secondary) }
                    Button(AppLocalization.localized("Choose File…")) {
                        Task {
                            let panel = NSOpenPanel()
                            panel.title = AppLocalization.localized("Original File")
                            panel.directoryURL = signature.deletingLastPathComponent()
                            if await panel.begin() == .OK {
                                original = panel.url
                                results = []
                                error = nil
                            }
                        }
                    }
                    .disabled(running)
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if results.isEmpty && error == nil && !running {
                        Text(appLocalized: "Choose the file that was signed, then verify it with the signer’s public key.")
                            .foregroundStyle(.secondary)
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                    ForEach(results.indices, id: \.self) { index in
                        let result = results[index]
                        let valid = result.status == "valid"
                        VStack(alignment: .leading, spacing: 5) {
                            Label(AppLocalization.localized(result.status == "unknownSigner"
                                ? "Import the signer’s public key and try again." : result.statusKey),
                                  systemImage: valid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(valid ? Color.green : result.status == "invalid" ? Color.red : Color.orange)
                            if let identity = result.identity { Text(identity) }
                            Text(result.fingerprint.flatMap { $0.isEmpty ? nil : $0 } ?? result.keyID)
                                .font(.callout.monospaced())
                        }
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                if running { ProgressView().controlSize(.small) }
                Button(AppLocalization.localized("Verify Signature")) { running = true }
                    .disabled(original == nil || original == signature || running)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .onAppear {
            let candidate = signature.deletingPathExtension()
            if (try? candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                original = candidate
            }
        }
        .task(id: running) {
            guard running, let original else { return }
            defer { running = false }
            results = []
            error = nil
            do { results = try await PGPService.verify(signature: signature, original: original) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func path(_ url: URL) -> some View {
        Text(url.path).lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(url.path).textSelection(.enabled)
    }
}
