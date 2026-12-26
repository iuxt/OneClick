import AppKit
import Combine
import SwiftUI

/// Credentials remain in view state and are cleared whenever an attempt is submitted.
struct ArchiveFormState {
    var format = ArchiveCompressionFormat(rawValue: UserDefaults.group.string(forKey: "archiveCompressionFormat") ?? "") ?? .zip
    var level = ArchiveCompressionLevel.loadDefault(from: .group)
    var encrypted: Bool { !password.isEmpty || !confirmation.isEmpty }
    var password = ""
    var confirmation = ""
    var splitVolumes = false
    var volumePreset = ArchiveVolumePreset.cd
    var customVolumeSize = "100"
    var volumeUnit = ArchiveVolumeUnit.mebibytes
    var solid = true
    var verifyAfterCompression = false
    var excludeMacResourceFiles = true
    var deletesSourcesAfterSuccess = false
    var separately = false
    var zipUsesAES256 = true
    var encryptFileNames = true
    var windowsSelfExtracting = false
    var diskImageFormat = ArchiveDiskImageFormat.lzfse
    var volumeName = ""
    var volumeSizeText = ""

    var volumeSize: UInt64? {
        guard format.supportsVolumes, !windowsSelfExtracting else { return nil }
        if !volumeSizeText.trimmingCharacters(in: .whitespaces).isEmpty {
            return Self.parseVolumeSize(volumeSizeText)
        }
        guard splitVolumes else { return nil }
        return volumePreset.bytes ?? volumeUnit.bytes(for: customVolumeSize)
    }

    var volumeSizeError: String? {
        (splitVolumes || !volumeSizeText.trimmingCharacters(in: .whitespaces).isEmpty)
            && format.supportsVolumes && !windowsSelfExtracting && volumeSize == nil
            ? ArchiveError.invalidVolumeSize.localizedDescription : nil
    }

    static func parseVolumeSize(_ text: String) -> UInt64? {
        let value = text.trimmingCharacters(in: .whitespaces).uppercased()
        let units: [(String, Double)] = [("GIB", 1_073_741_824), ("MIB", 1_048_576), ("KIB", 1_024),
                                         ("GB", 1_000_000_000), ("MB", 1_000_000), ("KB", 1_000), ("B", 1)]
        for (suffix, multiplier) in units where value.hasSuffix(suffix) {
            let number = value.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            guard !number.isEmpty, number.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
                  let amount = Double(number), amount.isFinite else { return nil }
            let bytes = amount * multiplier
            guard bytes >= 1, bytes < Double(Int64.max), bytes.rounded(.down) == bytes else { return nil }
            return UInt64(bytes)
        }
        return ArchiveVolumeUnit.bytes.bytes(for: value)
    }

    var passwordError: String? {
        guard encrypted else { return nil }
        if password.isEmpty { return AppLocalization.localized("Enter the password first.") }
        if password.utf8.count > 1_024 || password.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) {
            return ArchiveError.invalidPassword.localizedDescription
        }
        if format == .zip && !ArchiveService.isValidZIPPassword(password) {
            return ArchiveError.invalidZIPPassword.localizedDescription
        }
        if !confirmation.isEmpty && password != confirmation {
            return AppLocalization.localized("Passwords do not match.")
        }
        return nil
    }

    var canCompress: Bool {
        volumeSizeError == nil && (format != .dmg || ArchiveService.isValidVolumeName(volumeName))
            && (!encrypted || (!password.isEmpty && password == confirmation && passwordError == nil && format.supportsPassword))
    }

    func canSubmitPassword(for operation: ArchiveOperation) -> Bool {
        !password.isEmpty && (!operation.isEncryptedCompression || password == confirmation)
            && (operation != .encryptedZip || ArchiveService.isValidZIPPassword(password))
    }

    mutating func clearPassword() {
        password = ""
        confirmation = ""
    }
}

struct ArchiveView: View {
    @ObservedObject var model: ArchiveViewModel
    let maximumContentHeight: CGFloat
    let contentHeightChanged: (CGFloat) -> Void
    let close: () -> Void
    var minimumContentWidth: CGFloat = 500
    @State var form = ArchiveFormState()
    @State private var rowsHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    // A batch can request different passwords. Resolve one pending prompt at a time,
    // while keeping completed results and the remaining queue visible.
    private var pendingRow: ArchiveViewModel.Row? {
        model.pendingRow
    }

    private var canSubmit: Bool {
        guard !model.isRunning, let row = pendingRow else { return false }
        return row.needsConfiguration ? form.canCompress : form.canSubmitPassword(for: row.request.operation)
    }

    private var submitTitle: String {
        guard let row = pendingRow else { return "Create Archive" }
        if row.needsConfiguration { return "Create Archive" }
        switch row.request.operation {
        case .encryptedSevenZip: return "Create Encrypted 7Z"
        case .encryptedZip: return "Create Encrypted ZIP"
        default: return "Unlock and Extract"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.isRunning || model.shouldCloseAutomatically {
                ArchiveActivityView(activity: model.activity, cancel: close)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    if pendingRow?.needsConfiguration == true {
                        // Measure every configuration row; a lazy stack only
                        // knows the height of content already in its viewport.
                        VStack(alignment: .leading, spacing: 8) {
                            archiveRows
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
                    } else {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            archiveRows
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: pendingRow?.needsConfiguration == true
                       ? min(rowsHeight, max(0, maximumContentHeight - footerHeight - 1))
                       : nil)

                Divider()
                HStack(spacing: 12) {
                    Spacer()
                    if pendingRow != nil {
                        Button(AppLocalization.localized("Cancel"), action: close)
                            .buttonStyle(.glass)
                            .keyboardShortcut(.cancelAction)
                        Button(AppLocalization.localized(submitTitle), action: submit)
                            .buttonStyle(.glassProminent)
                            .keyboardShortcut(.defaultAction)
                            .disabled(!canSubmit)
                    } else {
                        Button(AppLocalization.localized("Done"), action: close)
                            .buttonStyle(.glassProminent)
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .controlSize(pendingRow?.needsConfiguration == true ? .regular : .large)
                .padding(.horizontal, pendingRow?.needsConfiguration == true ? 14 : 20)
                .padding(.vertical, pendingRow?.needsConfiguration == true ? 10 : 14)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
            }
        }
        .frame(minWidth: minimumContentWidth, minHeight: model.isRunning || model.shouldCloseAutomatically ? 80 : 280)
        .fixedSize(horizontal: false, vertical: pendingRow?.needsConfiguration == true && !model.isRunning)
        .background(ArchiveFormatTitlebarAccessory(
            format: $form.format,
            isVisible: pendingRow?.needsConfiguration == true && !model.isRunning
        ).frame(width: 0, height: 0))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeightChanged($0) }
        .onAppear { model.start() }
        .onChange(of: pendingRow?.id) { form.clearPassword() }
        .onChange(of: form.format) {
            if !form.format.supportsPassword {
                form.clearPassword()
            }
            if !form.format.supportsVolumes {
                form.splitVolumes = false
                form.volumeSizeText = ""
            }
            if form.format != .sevenZip { form.windowsSelfExtracting = false }
        }
    }

    private var archiveRows: some View {
        ForEach(model.rows) { row in
            archiveRow(row)
            if row.id != model.rows.last?.id {
                Divider()
            }
        }
    }

    private func archiveRow(_ row: ArchiveViewModel.Row) -> some View {
        VStack(alignment: .leading, spacing: row.needsConfiguration ? 8 : 14) {
            Text(row.request.urls.map(\.lastPathComponent).joined(separator: ", "))
                .font(.headline).lineLimit(2).textSelection(.enabled)
            if let error = row.error {
                Text(error).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let output = row.output {
                if row.request.verifyAfterCompression && !row.request.operation.isExtraction {
                    Label(AppLocalization.localized("Archive verification passed."), systemImage: "checkmark.shield")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(output.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Button(AppLocalization.localized("Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([output])
                }
            } else {
                if row.id == pendingRow?.id {
                    Group {
                        if row.needsConfiguration {
                            ArchiveCompressionForm(form: $form)
                        } else if row.needsPassword {
                            ArchivePasswordForm(operation: row.request.operation, form: $form, submit: submit)
                        }
                    }
                    .padding(.vertical, row.needsConfiguration ? 4 : 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(model.isRunning)
                } else if !row.isRunning && row.error == nil {
                    Text(appLocalized: "Waiting…").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func submit() {
        guard canSubmit, let row = pendingRow else { return }
        if row.needsConfiguration && form.deletesSourcesAfterSuccess {
            guard AlertDeleteConfirmation().confirmArchiveDeletion(urls: row.request.urls, extracting: false) else { return }
        }
        let options = form
        let password = options.encrypted ? options.password : nil
        form.clearPassword()
        if row.needsConfiguration {
            model.submitCompression(for: row.id, format: options.format, level: options.level,
                                    password: password, volumeSize: options.volumeSize,
                                    solid: options.format == .sevenZip ? options.solid : nil,
                                    verifyAfterCompression: options.verifyAfterCompression,
                                    excludeMacResourceFiles: options.excludeMacResourceFiles,
                                    deletesSourcesAfterSuccess: options.deletesSourcesAfterSuccess,
                                    separately: options.separately, zipUsesAES256: options.zipUsesAES256,
                                    encryptFileNames: options.encryptFileNames,
                                    windowsSelfExtracting: options.windowsSelfExtracting,
                                    diskImageFormat: options.diskImageFormat, volumeName: options.volumeName)
        } else {
            model.submitPassword(for: row.id, password: options.password)
        }
    }
}

private struct ArchiveFormatTitlebarAccessory: NSViewRepresentable {
    @Binding var format: ArchiveCompressionFormat
    let isVisible: Bool

    func makeNSView(context: Context) -> ArchiveFormatTitlebarHostView {
        ArchiveFormatTitlebarHostView()
    }

    func updateNSView(_ view: ArchiveFormatTitlebarHostView, context: Context) {
        view.update(format: $format, isVisible: isVisible)
    }

    static func dismantleNSView(_ view: ArchiveFormatTitlebarHostView, coordinator: ()) {
        view.removeAccessory()
    }
}

private final class ArchiveFormatTitlebarHostView: NSView {
    private var format: Binding<ArchiveCompressionFormat> = .constant(.zip)
    private var isPickerVisible = false
    private weak var installedWindow: NSWindow?
    private var accessory: NSTitlebarAccessoryViewController?
    private var previousTitleVisibility: NSWindow.TitleVisibility = .visible

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAccessory()
    }

    func update(format: Binding<ArchiveCompressionFormat>, isVisible: Bool) {
        self.format = format
        isPickerVisible = isVisible
        updateAccessory()
    }

    func removeAccessory() {
        if let installedWindow, let accessory,
           let index = installedWindow.titlebarAccessoryViewControllers.firstIndex(of: accessory) {
            installedWindow.removeTitlebarAccessoryViewController(at: index)
            installedWindow.titleVisibility = previousTitleVisibility
        }
        accessory = nil
        installedWindow = nil
    }

    private func updateAccessory() {
        if installedWindow !== window || !isPickerVisible { removeAccessory() }
        guard let window, isPickerVisible else { return }
        let picker = ArchiveFormatPicker(format: format)
        if let host = accessory?.view as? NSHostingView<ArchiveFormatPicker> {
            host.rootView = picker
            return
        }
        let host = NSHostingView(rootView: picker)
        host.frame = NSRect(x: 0, y: 0, width: 156, height: 28)
        let accessory = NSTitlebarAccessoryViewController()
        // A trailing accessory shares the native titlebar with the traffic lights.
        accessory.layoutAttribute = .trailing
        accessory.view = host
        previousTitleVisibility = window.titleVisibility
        window.titleVisibility = .hidden
        installedWindow = window
        self.accessory = accessory
        window.addTitlebarAccessoryViewController(accessory)
    }
}

private struct ArchiveFormatPicker: View {
    @Binding var format: ArchiveCompressionFormat

    var body: some View {
        Menu {
            Picker(AppLocalization.localized("Archive Format"), selection: $format) {
                ForEach(ArchiveCompressionFormat.allCases, id: \.self) { format in
                    Label(format.rawValue, systemImage: format == .dmg ? "externaldrive" : "doc.zipper")
                        .tag(format)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(format.rawValue, systemImage: format == .dmg ? "externaldrive" : "doc.zipper")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .buttonStyle(.plain)
        .frame(width: 140, height: 26)
        .controlSize(.regular)
        .glassEffect(.regular.interactive(), in: Capsule())
        .accessibilityLabel(AppLocalization.localized("Archive Format"))
        .accessibilityValue(format.rawValue)
        .padding(.trailing, 8)
        .frame(maxHeight: .infinity)
    }
}

private struct ArchiveActivityView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var activity: ArchiveViewModel.Activity
    let cancel: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: activity.isVerifying ? "checkmark.shield.fill" : "archivebox.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 48, height: 48)
                .background(.tint.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(appLocalized: activity.isVerifying ? "Verifying archive…" : "Processing archive…")
                        .font(.headline)
                    Spacer(minLength: 8)
                    Text(percentageText)
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(appLocalized: "Overall Progress")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    CatProgressBar(
                        fraction: activity.state.overallFraction,
                        accessibilityLabel: AppLocalization.localized("Overall Progress")
                    )
                }
            }

            Button(action: cancel) {
                Image(systemName: "xmark")
                    .font(.body.weight(.medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.glass)
            .keyboardShortcut(.cancelAction)
            .help(AppLocalization.localized("Cancel"))
            .accessibilityLabel(AppLocalization.localized("Cancel"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: activity.state.overallFraction)
    }

    private var percentageText: String {
        activity.state.overallFraction.map { "\(Int(($0 * 100).rounded(.down)))%" } ?? "—"
    }
}

private struct ArchiveCompressionForm: View {
    @Binding var form: ArchiveFormState
    @State private var showsPassword = false
    private let levels = ArchiveCompressionLevel.allCases

    private var levelIndex: Binding<Double> {
        Binding {
            Double(levels.firstIndex(of: form.level) ?? 3)
        } set: { value in
            form.level = levels[Int(value.rounded())]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 12) {
                compressionLevel

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    if form.format == .dmg {
                        GridRow {
                            Text(appLocalized: "Volume Name")
                            inputField {
                                TextField(AppLocalization.localized("Custom Name"), text: $form.volumeName)
                            }
                        }
                    } else if form.format.supportsVolumes {
                        GridRow {
                            Text(appLocalized: "Split Volume Size")
                            inputField {
                                TextField(AppLocalization.localized("e.g. 5 MB"), text: $form.volumeSizeText)
                                Menu {
                                    Button(AppLocalization.localized("Do Not Split")) { form.volumeSizeText = "" }
                                    ForEach(["5 MB", "100 MB", "700 MiB", "4.7 GB", "4095 MiB"], id: \.self) { size in
                                        Button(size) { form.volumeSizeText = size }
                                    }
                                } label: {
                                    Image(systemName: "chevron.down")
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .frame(width: 20, height: 20)
                                .accessibilityLabel(AppLocalization.localized("Volume Size"))
                            }
                            .disabled(form.windowsSelfExtracting)
                        }
                    }
                    if form.format.supportsPassword {
                        GridRow {
                            Text(appLocalized: "Password")
                            inputField {
                                Group {
                                    if showsPassword {
                                        TextField(AppLocalization.localized("Password"), text: $form.password)
                                    } else {
                                        SecureField(AppLocalization.localized("Password"), text: $form.password)
                                    }
                                }
                                .labelsHidden()
                                Button {
                                    showsPassword.toggle()
                                } label: {
                                    Image(systemName: showsPassword ? "eye.slash" : "eye")
                                        .frame(width: 20, height: 20)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(AppLocalization.localized(showsPassword ? "Hide Password" : "Show Password"))
                            }
                        }
                        GridRow {
                            Text(appLocalized: "Confirm Password")
                            inputField {
                                Group {
                                    if showsPassword {
                                        TextField(AppLocalization.localized("Confirm Password"), text: $form.confirmation)
                                    } else {
                                        SecureField(AppLocalization.localized("Confirm Password"), text: $form.confirmation)
                                    }
                                }
                                .labelsHidden()
                            }
                        }
                    }
                    if form.format == .dmg {
                        GridRow {
                            Text(appLocalized: "Disk Image Format")
                            Picker(AppLocalization.localized("Disk Image Format"), selection: $form.diskImageFormat) {
                                ForEach(ArchiveDiskImageFormat.allCases, id: \.self) { format in
                                    Text(format.title).tag(format)
                                }
                            }
                            .labelsHidden()
                        }
                    }
                }
                .textFieldStyle(.roundedBorder)
                .controlSize(.regular)

                VStack(alignment: .leading, spacing: 8) {
                    if !form.format.supportsPassword {
                        Label(AppLocalization.localized("TAR.GZ does not support passwords."), systemImage: "lock.open")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if !form.encrypted {
                        Label(AppLocalization.localized("Not encrypted. Enter a password to encrypt."), systemImage: "lock.open")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if form.format == .zip && !form.password.isEmpty {
                        Toggle(AppLocalization.localized("Use AES-256 Encryption"), isOn: $form.zipUsesAES256)
                    } else if form.format == .sevenZip {
                        if !form.password.isEmpty {
                            Toggle(AppLocalization.localized("Encrypt File Names"), isOn: $form.encryptFileNames)
                        }
                        Toggle(AppLocalization.localized("Solid Compression"), isOn: $form.solid)
                        Toggle(AppLocalization.localized("Windows Self-Extracting Archive"), isOn: $form.windowsSelfExtracting)
                    }
                    if let error = form.volumeSizeError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                    if let error = form.passwordError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                    if form.format == .dmg && !ArchiveService.isValidVolumeName(form.volumeName) {
                        Text(appLocalized: "Enter a volume name without slashes, colons or line breaks (up to 255 UTF-8 bytes).")
                            .font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))

            VStack(alignment: .leading, spacing: 8) {
                if form.format != .dmg {
                    let tarMetadataHelp = "This can speed up TAR.GZ compression of folders with many small files. Resource forks and extended attributes are omitted."
                    Toggle(AppLocalization.localized("Exclude Mac Resource Files"), isOn: $form.excludeMacResourceFiles)
                        .help(form.format == .tarGzip ? AppLocalization.localized(tarMetadataHelp) : "")
                        .accessibilityHint(form.format == .tarGzip ? AppLocalization.localized(tarMetadataHelp) : "")
                }
                Toggle(AppLocalization.localized("Verify After Compression"), isOn: $form.verifyAfterCompression)
                Toggle(AppLocalization.localized("Compress Each Item Separately"), isOn: $form.separately)
                Divider()
                Toggle(isOn: $form.deletesSourcesAfterSuccess) {
                    Label {
                        Text(appLocalized: "Delete Source Files After Compression")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                if form.deletesSourcesAfterSuccess {
                    Text(appLocalized: "This cannot be undone and will not move items to Trash.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 2)
        }
        .toggleStyle(.checkbox)
        .onChange(of: form.diskImageFormat) {
            if form.diskImageFormat == .readOnly { form.level = .store }
            else if form.level == .store { form.level = .normal }
        }
        .onChange(of: form.windowsSelfExtracting) {
            if form.windowsSelfExtracting {
                form.volumeSizeText = ""
                form.splitVolumes = false
            }
        }
    }

    private func inputField<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6, content: content)
            .textFieldStyle(.plain)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.separator.opacity(0.5), lineWidth: 1)
            }
    }

    private var compressionLevel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(appLocalized: "Compression Level")
                Text(form.level.title)
            }
            .font(.headline)
            Slider(value: levelIndex, in: 0...Double(levels.count - 1), step: 1) {
                Text(appLocalized: "Compression Level")
            }
            .labelsHidden()
            .disabled(form.format == .dmg && form.diskImageFormat != .zlib)
            HStack(spacing: 0) {
                ForEach(Array(levels.enumerated()), id: \.element) { index, level in
                    if index > 0 { Spacer(minLength: 0) }
                    Text(level.title)
                        .foregroundStyle(form.level == level ? .primary : .secondary)
                }
            }
            .font(.caption)
            if form.format == .dmg && form.diskImageFormat != .zlib {
                Text(appLocalized: "Compression level is available for Zlib disk images only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ArchivePasswordForm: View {
    let operation: ArchiveOperation
    @Binding var form: ArchiveFormState
    let submit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if operation.isEncryptedCompression {
                Text(appLocalized: operation == .encryptedSevenZip
                     ? "AES-256 protects file contents and file names."
                     : "AES-256 protects file contents. File names remain visible.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SecureField(AppLocalization.localized("Password"), text: $form.password)
                .onSubmit(submit)
            if operation.isEncryptedCompression {
                SecureField(AppLocalization.localized("Confirm Password"), text: $form.confirmation)
                    .onSubmit(submit)
                if !form.confirmation.isEmpty && form.confirmation != form.password {
                    Text(appLocalized: "Passwords do not match.").font(.caption).foregroundStyle(.red)
                }
                if operation == .encryptedZip && !form.password.isEmpty && !ArchiveService.isValidZIPPassword(form.password) {
                    Text(appLocalized: "ZIP passwords must use 1–99 printable ASCII characters. Use Encrypted 7Z for other characters.")
                        .font(.caption).foregroundStyle(.red)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }
}
