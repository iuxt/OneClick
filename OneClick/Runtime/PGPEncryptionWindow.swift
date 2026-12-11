import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
protocol PGPEncryptionPresenting: AnyObject {
    func show(files: [URL])
}

@MainActor
final class PGPEncryptionWindowPresenter: NSObject, PGPEncryptionPresenting, NSWindowDelegate {
    static let shared = PGPEncryptionWindowPresenter()
    private var contentHeights: [NSWindow: CGFloat] = [:]
    private let contentWidth: CGFloat = 590

    func show(files: [URL]) {
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        window.title = AppLocalization.localized("Sign/Encrypt with PGP…")
        window.styleMask = [.titled, .closable]
        window.applyOneClickChrome()

        let view = PGPEncryptionView(files: files, contentHeightChanged: { [weak self, weak window] height in
            guard let self, let window, self.contentHeights[window] != nil else { return }
            self.contentHeights[window] = height
            self.fitContent(in: window)
        }, close: { [weak window] in
            window?.close()
        })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        window.contentViewController = host
        let initialHeight: CGFloat = 260
        contentHeights[window] = initialHeight
        window.setContentSize(NSSize(width: contentWidth, height: initialHeight))
        window.center()
        window.delegate = self
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            fitContent(in: window)
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            contentHeights.removeValue(forKey: window)
        }
    }

    private func fitContent(in window: NSWindow) {
        guard let height = contentHeights[window] else { return }
        let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame
        let contentRect = NSRect(x: 0, y: 0, width: contentWidth, height: ceil(height))
        var frame = window.frameRect(forContentRect: contentRect)
        frame.origin.x = window.frame.minX
        let top = min(window.frame.maxY, visibleFrame?.maxY ?? window.frame.maxY)
        if let visibleFrame {
            frame.size.height = min(frame.height, visibleFrame.height)
            frame.origin.y = max(top - frame.height, visibleFrame.minY)
        } else {
            frame.origin.y = top - frame.height
        }
        if frame != window.frame { window.setFrame(frame, display: true) }
    }
}

private struct PGPEncryptionView: View {
    private struct Result: Identifiable {
        let input: URL
        let output: URL?
        let error: String?
        var id: URL { input }
    }

    let files: [URL]
    let contentHeightChanged: (CGFloat) -> Void
    let close: () -> Void
    @AppStorage(PGPOutputFormat.preferenceKey, store: .group) private var format: PGPOutputFormat = .defaultFormat
    @AppStorage(PGPOutputFormat.separateFilesKey, store: .group) private var defaultSeparately = PGPOutputFormat.defaultSeparately

    @State private var keys: [PGPKey] = []
    @State private var sign = false
    @State private var encryptForSelf = false
    @State private var encryptForOthers = true
    @State private var encryptWithPassword = false
    @State private var signerID: String?
    @State private var selfID: String?
    @State private var selected: Set<String> = []
    @State private var search = ""
    @State private var signingPassphrase = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var separately = true
    @State private var compressZIP = false
    @State private var outputFile: URL?
    @State private var outputDirectory: URL?
    @State private var refreshID = 0
    @State private var initializedKeyOptions = false
    @State private var loading = true
    @State private var keyError: String?
    @State private var task: Task<Void, Never>?
    @State private var results: [Result] = []
    @State private var finished = false
    @State private var cancelled = false
    @State private var rowsHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    private var signingKeys: [PGPKey] { keys.filter(\.canSign) }
    private var ownKeys: [PGPKey] { keys.filter { $0.hasEncryptionSecret && $0.recipient != nil } }
    private var recipients: [PGPRecipient] { keys.compactMap(\.recipient) }
    private var encrypts: Bool { encryptForSelf || encryptForOthers || encryptWithPassword }
    private var signsOnly: Bool { sign && !encrypts }
    private var jobs: [PGPEncryptionJob] {
        PGPEncryptionJob.make(files: files, separately: separately, format: format, detachedSignature: signsOnly,
                              outputFile: outputFile, outputDirectory: outputDirectory)
    }
    private var outputs: [URL] { results.compactMap(\.output) }

    private func filterRecipients(_ recipients: [PGPRecipient], query: String) -> [PGPRecipient] {
        guard !query.isEmpty else { return recipients }
        let fingerprintQuery = query.filter { !$0.isWhitespace }
        return recipients.filter { recipient in
            recipient.fingerprint.localizedCaseInsensitiveContains(fingerprintQuery)
                || recipient.userIDs.contains { $0.localizedStandardContains(query) }
        }
    }

    private var actionKey: String {
        if signsOnly { return "Sign" }
        return sign ? "Sign and Encrypt" : "Encrypt"
    }

    private var canStart: Bool {
        guard !jobs.isEmpty, sign || encrypts else { return false }
        if sign {
            guard !loading, signingKeys.contains(where: { $0.id == signerID }),
                  signingPassphrase.isEmpty || PGPService.acceptsDecryptionPassphrase(signingPassphrase) else { return false }
        }
        if encryptForSelf {
            guard !loading, ownKeys.contains(where: { $0.id == selfID }) else { return false }
        }
        if encryptForOthers {
            guard !loading, !selected.isEmpty else { return false }
        }
        return !encryptWithPassword || (PGPService.acceptsDecryptionPassphrase(password) && password.utf8.elementsEqual(confirmation.utf8))
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if task != nil || finished {
                        resultsView
                    } else {
                        protectionOptions
                        Divider()
                        outputOptions
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack(spacing: 0) {
                Divider()
                footer.padding(.horizontal, 20).padding(.vertical, 12)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
        }
        .onChange(of: rowsHeight + footerHeight) {
            guard rowsHeight > 0, footerHeight > 0 else { return }
            contentHeightChanged(rowsHeight + footerHeight)
        }
        .onAppear { separately = defaultSeparately }
        .onChange(of: signsOnly) { outputFile = nil }
        .onChange(of: format) { outputFile = nil }
        .task(id: refreshID) { await loadKeys() }
        .onDisappear { task?.cancel() }
    }

    private var protectionOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if files.count == 1, let file = files.first {
                    Label(file.lastPathComponent, systemImage: "doc")
                        .lineLimit(1).truncationMode(.middle).help(file.path)
                        .font(.headline)
                } else {
                    Label(String(format: AppLocalization.localized("%lld files selected"), Int64(files.count)), systemImage: "doc.on.doc")
                        .font(.headline)
                }
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button { refreshID += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .help(AppLocalization.localized("Refresh"))
                    .accessibilityLabel(AppLocalization.localized("Refresh"))
                    .disabled(loading)
            }
            if let keyError {
                Label(keyError, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            }
            option("Encrypt for Others", isOn: $encryptForOthers) {
                recipientPicker
            }
            .disabled(loading)
            option("Sign as", isOn: $sign) {
                keyPicker("Signing Key", keys: signingKeys, selection: $signerID, emptyKey: "No usable signing keys.")
                if signerID != nil {
                    SecureField(AppLocalization.localized("Signing key passphrase (if required)"), text: $signingPassphrase)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(AppLocalization.localized("Signing key passphrase (if required)"))
                    if !signingPassphrase.isEmpty, !PGPService.acceptsDecryptionPassphrase(signingPassphrase) {
                        Text(appLocalized: "Enter a single-line passphrase (up to 511 UTF-8 bytes).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(loading)
            .onChange(of: signerID) { signingPassphrase = "" }
            .onChange(of: sign) { if !sign { signingPassphrase = "" } }
            option("Encrypt for Me", isOn: $encryptForSelf) {
                keyPicker("Encrypt for Me", keys: ownKeys, selection: $selfID, emptyKey: "No usable personal encryption keys.")
            }
            .disabled(loading)
            option("Encrypt with Password", isOn: $encryptWithPassword) {
                Text(appLocalized: "Anyone who has this password can decrypt the files.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    SecureField(AppLocalization.localized("Password"), text: $password)
                    SecureField(AppLocalization.localized("Confirm Password"), text: $confirmation)
                }
                .textFieldStyle(.roundedBorder)
                if !password.isEmpty, !PGPService.acceptsDecryptionPassphrase(password) {
                    Text(appLocalized: "Enter a single-line passphrase (up to 511 UTF-8 bytes).")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !confirmation.isEmpty, !password.utf8.elementsEqual(confirmation.utf8) {
                    Text(appLocalized: "Passwords do not match.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: encryptWithPassword) {
                if !encryptWithPassword {
                    password = ""
                    confirmation = ""
                }
            }
        }
    }

    private func option<Content: View>(_ title: String, isOn: Binding<Bool>, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: isOn) { Text(appLocalized: title).fontWeight(.medium) }
                .toggleStyle(.checkbox)
            if isOn.wrappedValue {
                VStack(alignment: .leading, spacing: 6, content: content)
                    .padding(.leading, 20)
            }
        }
    }

    @ViewBuilder
    private func keyPicker(_ title: String, keys: [PGPKey], selection: Binding<String?>, emptyKey: String) -> some View {
        if !keys.isEmpty {
            Picker(AppLocalization.localized(title), selection: selection) {
                if selection.wrappedValue == nil {
                    Text(appLocalized: "Select a key…").tag(nil as String?)
                }
                ForEach(keys) { key in
                    Text("\(key.primaryIdentity ?? key.fingerprint) · \(key.fingerprint.suffix(16))")
                        .tag(Optional(key.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(AppLocalization.localized(title))
            .help(selection.wrappedValue ?? "")
            .disabled(loading)
        } else if !loading && keyError == nil {
            Text(appLocalized: emptyKey).font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var recipientPicker: some View {
        let recipients = self.recipients
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = filterRecipients(recipients, query: query)
        let matchingIDs = Set(matches.map(\.id))
        let rowHeight: CGFloat = 44

        if !recipients.isEmpty {
            OneClickPanel {
                VStack(spacing: 0) {
                    VStack(spacing: 8) {
                        recipientSearchBar
                        recipientSelectionActions(matchingIDs: matchingIDs, searching: !query.isEmpty)
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.035))

                    Divider()

                    Group {
                        if matches.isEmpty {
                            Text(appLocalized: "No matching PGP recipients.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    ForEach(matches) { recipient in
                                        recipientRow(recipient)
                                            .frame(height: rowHeight)
                                            .overlay(alignment: .top) {
                                                if recipient.id != matches.first?.id {
                                                    Divider().padding(.leading, 36)
                                                        .allowsHitTesting(false)
                                                }
                                            }
                                    }
                                }
                            }
                            .scrollBounceBehavior(.basedOnSize)
                        }
                    }
                    .frame(height: rowHeight * CGFloat(min(recipients.count, 5)))
                }
            }
        } else if !loading && keyError == nil {
            Text(appLocalized: "Import recipient public keys in Settings → OpenPGP → Key Management, then refresh.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var recipientSearchBar: some View {
        let title = AppLocalization.localized("Search by name, email, or fingerprint")
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(title, text: $search)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(title)
            if !search.isEmpty {
                let clearTitle = AppLocalization.localized("Clear Search")
                Button(clearTitle, systemImage: "xmark.circle.fill") { search = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(clearTitle)
            }
        }
    }

    private func recipientSelectionActions(matchingIDs: Set<String>, searching: Bool) -> some View {
        HStack(spacing: 8) {
            Button(AppLocalization.localized(searching ? "Select Results" : "Select All")) {
                selected.formUnion(matchingIDs)
            }
            .disabled(matchingIDs.isSubset(of: selected))

            Button(AppLocalization.localized(searching ? "Invert Results" : "Invert Selection")) {
                selected.formSymmetricDifference(matchingIDs)
            }
            .disabled(matchingIDs.isEmpty)

            Button(AppLocalization.localized("Clear Selection")) { selected.removeAll() }
                .disabled(selected.isEmpty)

            Spacer(minLength: 0)
            Text(String(format: AppLocalization.localized("%lld selected"), Int64(selected.count)))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .controlSize(.small)
        .font(.callout)
    }

    private func recipientRow(_ recipient: PGPRecipient) -> some View {
        let selection = Binding(
            get: { selected.contains(recipient.id) },
            set: { checked in
                if checked { selected.insert(recipient.id) } else { selected.remove(recipient.id) }
            }
        )
        let isSelected = selection.wrappedValue
        return Button {
            selection.wrappedValue.toggle()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(recipient.displayName)
                    if !recipient.userIDs.isEmpty {
                        Text(recipient.fingerprint)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(isSelected ? Color.accentColor.opacity(0.10) : .clear)
        }
        .buttonStyle(.plain)
        .help((recipient.userIDs + [recipient.fingerprint]).joined(separator: "\n"))
        .accessibilityRepresentation {
            Toggle(recipient.displayName, isOn: selection)
                .toggleStyle(.checkbox)
        }
    }

    private var outputOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(appLocalized: jobs.count == 1 ? "Output File" : "Output Files").font(.headline)
                Spacer()
                if jobs.count == 1 ? outputFile != nil : outputDirectory != nil {
                    Button(AppLocalization.localized("Reset")) {
                        if jobs.count == 1 { outputFile = nil } else { outputDirectory = nil }
                    }
                }
                Button(AppLocalization.localized("Choose Output…"), action: chooseOutput)
                    .disabled(jobs.isEmpty)
            }
            OneClickPanel {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(jobs.indices, id: \.self) { index in
                            let job = jobs[index]
                            Label(job.destination.path, systemImage: signsOnly ? "signature" : "lock.doc")
                                .lineLimit(1).truncationMode(.middle)
                                .help(job.destination.path)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: CGFloat(12 + 20 * min(jobs.count, 3)))
            }
            if signsOnly {
                Text(appLocalized: "A detached signature is created for each file.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if files.count > 1 {
                Toggle(AppLocalization.localized("Encrypt each file separately"), isOn: $separately)
                    .toggleStyle(.checkbox)
                if !separately, (jobs.first?.files.count ?? 0) > 1 {
                    Text(appLocalized: "The selected files will be encrypted as one ZIP archive.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if encrypts {
                Toggle(AppLocalization.localized("OpenPGP ZIP Compression"), isOn: $compressZIP)
                    .toggleStyle(.checkbox)
            }
        }
    }

    private func chooseOutput() {
        guard let first = jobs.first?.destination, let window = NSApp.keyWindow else { return }
        if jobs.count == 1 {
            let panel = NSSavePanel()
            panel.title = AppLocalization.localized("Output File")
            panel.directoryURL = first.deletingLastPathComponent()
            panel.nameFieldStringValue = first.lastPathComponent
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            if let type = UTType(filenameExtension: first.pathExtension) {
                panel.allowedContentTypes = [type]
            }
            panel.beginSheetModal(for: window) { response in
                if response == .OK, let url = panel.url {
                    outputFile = url.pathExtension.caseInsensitiveCompare(first.pathExtension) == .orderedSame
                        ? url : url.appendingPathExtension(first.pathExtension)
                }
            }
        } else {
            let panel = NSOpenPanel()
            panel.title = AppLocalization.localized("Output Folder")
            panel.directoryURL = first.deletingLastPathComponent()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.beginSheetModal(for: window) { response in
                if response == .OK { outputDirectory = panel.url }
            }
        }
    }

    private var resultsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            if finished {
                Text(appLocalized: cancelled ? "Cancelled" : "PGP Results").font(.headline)
            } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(appLocalized: cancelled ? "Cancelling…" : "Processing PGP files…").font(.headline)
                }
            }
            if !results.isEmpty {
                OneClickPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(results) { result in
                            if let output = result.output {
                                Label(output.lastPathComponent, systemImage: "checkmark.circle")
                                    .help(output.path)
                            } else if let error = result.error {
                                VStack(alignment: .leading, spacing: 4) {
                                    Label(result.input.lastPathComponent, systemImage: "exclamationmark.circle")
                                        .fontWeight(.medium)
                                    Text(error).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            if finished {
                if !outputs.isEmpty {
                    Button(AppLocalization.localized("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
                } else {
                    Button(AppLocalization.localized("Edit Options")) {
                        results = []
                        finished = false
                        cancelled = false
                    }
                }
                Button(AppLocalization.localized("Done"), action: close).keyboardShortcut(.defaultAction)
            } else {
                Button(AppLocalization.localized("Cancel")) {
                    if task != nil { cancel() } else { close() }
                }
                .keyboardShortcut(.cancelAction)
                .disabled(cancelled)
                if task == nil {
                    Button(AppLocalization.localized(actionKey), action: start)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canStart)
                }
            }
        }
    }

    private func loadKeys() async {
        loading = true
        keyError = nil
        do {
            let listing = try await PGPService.keys()
            guard !Task.isCancelled else { return }
            keys = listing
        } catch {
            guard !Task.isCancelled else { return }
            keyError = error.localizedDescription
            keys = []
        }
        selected.formIntersection(recipients.map(\.id))
        if !initializedKeyOptions, keyError == nil {
            signerID = signingKeys.first?.id
            selfID = ownKeys.first?.id
            sign = signerID != nil
            encryptForSelf = selfID != nil
            if recipients.isEmpty { encryptForOthers = false }
            initializedKeyOptions = true
        } else {
            if !signingKeys.contains(where: { $0.id == signerID }) { signerID = nil }
            if !ownKeys.contains(where: { $0.id == selfID }) { selfID = nil }
        }
        loading = false
    }

    private func start() {
        guard task == nil, canStart else { return }
        let jobs = self.jobs
        var recipients = encryptForOthers ? selected : []
        if encryptForSelf, let selfID { recipients.insert(selfID) }
        let options = PGPProtectionOptions(
            recipients: recipients,
            signingKey: sign ? signerID : nil,
            signingPassphrase: sign && !signingPassphrase.isEmpty ? signingPassphrase : nil,
            password: encryptWithPassword ? password : nil,
            compressZIP: encrypts && compressZIP
        )
        signingPassphrase = ""
        password = ""
        confirmation = ""
        task = Task {
            for job in jobs {
                do {
                    let output = try await PGPService.protect(job, options: options)
                    results.append(Result(input: job.files[0], output: output, error: nil))
                } catch is CancellationError {
                    break
                } catch {
                    results.append(Result(input: job.files[0], output: nil, error: error.localizedDescription))
                }
                if Task.isCancelled { break }
            }
            finished = true
            task = nil
        }
    }

    private func cancel() {
        guard let task else { return }
        cancelled = true
        task.cancel()
    }
}
