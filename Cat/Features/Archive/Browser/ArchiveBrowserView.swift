import AppKit
import QuickLook
import SwiftUI

struct ArchiveBrowserView: View {
    @ObservedObject var model: ArchiveBrowserModel
    var openArchive: ((URL) -> Void)? = nil
    let close: () -> Void
    @State private var showsErrorDetails = false
    @State private var password = ""
    @FocusState private var passwordFocused: Bool
    @FocusState private var searchFocused: Bool
    @State private var quickLookURL: URL?
    @State private var previewProgressVisible = false
    @State private var showsPreview = true
    @State private var expandAll = false
    @State private var expansionRequest = 0
    @State private var showsCreatedDate = false

    private var busy: Bool { model.loading || model.extracting || model.dragExtracting || model.verifying }
    private var canQuickLook: Bool {
        model.hasCurrentPreview
    }

    var body: some View {
        workspace
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(Text(verbatim: model.url.lastPathComponent))
            .navigationSubtitle(Text(verbatim: model.url.deletingLastPathComponent().path))
            .toolbar { archiveToolbar }
            .searchable(text: $model.search, placement: .toolbar, prompt: Text(appLocalized: "Search Archive"))
            .searchFocused($searchFocused)
            .onKeyPress(keys: ["f"], phases: .down) { event in
                guard event.modifiers == .command else { return .ignored }
                searchFocused = true
                return .handled
            }
            .overlay(alignment: .bottomTrailing) {
                VStack(alignment: .trailing, spacing: 8) {
                    archiveNotice
                    if model.error == nil { previewNotice }
                    if model.needsPassword && model.error == nil { passwordPrompt }
                }
                .padding(24)
            }
            .task { model.load() }
            .task(id: model.previewing) {
                previewProgressVisible = false
                guard model.previewing else { return }
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { return }
                previewProgressVisible = true
            }
            .onChange(of: model.selection) {
                quickLookURL = nil
                model.showPreview()
            }
            .quickLookPreview($quickLookURL)
            .onChange(of: model.loading) {
                if model.loading {
                    quickLookURL = nil
                    showsErrorDetails = false
                }
            }
    }

    @ToolbarContentBuilder private var archiveToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button(AppLocalization.localized("Refresh"), systemImage: "arrow.clockwise") { model.reload() }
                .keyboardShortcut("r")
                .help(AppLocalization.localized("Refresh"))
                .disabled(busy || model.needsPassword)
            viewOptions
            if !showsPreview {
                Button(AppLocalization.localized("Quick Look"), systemImage: "eye", action: openQuickLook)
                    .help(AppLocalization.localized("Quick Look"))
                    .disabled(!canQuickLook)
            }
            Button(AppLocalization.localized(showsPreview ? "Hide Preview" : "Show Preview"), systemImage: "sidebar.right") {
                showsPreview.toggle()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .help(AppLocalization.localized(showsPreview ? "Hide Preview" : "Show Preview"))
            .disabled(model.error != nil)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItemGroup(placement: .primaryAction) {
            Button(AppLocalization.localized("Verify Archive"), systemImage: "checkmark.shield") { model.verify() }
                .help(AppLocalization.localized("Verify Archive"))
                .disabled(busy || model.error != nil)
            Button(AppLocalization.localized("Extract Selected…"), systemImage: "square.and.arrow.down", action: chooseDestination)
                .help(AppLocalization.localized("Extract Selected…"))
                .disabled(busy || model.error != nil || model.selectedIDs.isEmpty)
        }
        ToolbarItem(placement: .primaryAction) {
            Button(AppLocalization.localized("Extract All Here")) { model.extract(closeWindow: close) }
                .help(model.url.deletingLastPathComponent().path)
                .disabled(busy || model.error != nil)
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.title = AppLocalization.localized("Extract Selected…")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = model.url.deletingLastPathComponent()
        panel.begin { response in
            if response == .OK, let folder = panel.url { model.extractSelected(into: folder) }
        }
    }

    private var encodingPicker: some View {
        Picker(AppLocalization.localized("Filename Encoding"), selection: Binding(
            get: { model.encoding }, set: model.changeEncoding
        )) {
            ForEach(ArchiveNameEncoding.allCases, id: \.self) { encoding in
                Text(encoding.title).tag(encoding)
            }
        }
        .disabled(busy)
    }

    @ViewBuilder private var archiveNotice: some View {
        if let progressMessage {
            progressNotice(progressMessage)
        } else {
            archiveResultNotice
        }
    }

    private var progressMessage: String? {
        if model.loading { return AppLocalization.localized("Reading archive…") }
        if model.extracting || model.dragExtracting { return AppLocalization.localized("Extracting…") }
        if model.verifying { return AppLocalization.localized("Verifying archive…") }
        return nil
    }

    @ViewBuilder private var archiveResultNotice: some View {
        if let error = model.extractionError {
            resultNotice(error, dismiss: { model.clearExtractionError() })
        } else if let error = model.verificationError {
            resultNotice(AppLocalization.localized("Archive verification failed."), detail: error,
                         dismiss: { model.clearVerificationResult() })
        } else if model.verificationPassed {
            let message = AppLocalization.localized("Archive verification passed. No errors found.")
            resultNotice(message, symbol: "checkmark.circle.fill", tint: .green, dismiss: { model.clearVerificationResult() })
                .task {
                    do { try await Task.sleep(for: .seconds(3)) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                    model.clearVerificationResult()
                }
        }
    }

    @ViewBuilder private var previewNotice: some View {
        if let error = model.previewError {
            resultNotice(AppLocalization.localized("Preview Unavailable"), detail: error, dismiss: { model.clearPreviewError() })
        } else if !busy && model.previewing && previewProgressVisible {
            progressNotice(AppLocalization.localized("Preparing preview…"))
        }
    }

    private func progressNotice(_ message: String) -> some View {
        noticeCard {
            HStack(spacing: 9) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .accessibilityHidden(true)
                Text(message).fontWeight(.medium)
            }
            .fixedSize()
        }
        .allowsHitTesting(false)
    }

    private func resultNotice(_ message: String, detail: String? = nil,
                              symbol: String = "exclamationmark.circle.fill", tint: Color = .red,
                              dismiss: (() -> Void)? = nil) -> some View {
        noticeCard {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(message)
                        .fontWeight(.medium)
                        .lineLimit(4)
                        .help(message)
                        .textSelection(.enabled)
                    if let detail {
                        Text(detail)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .help(detail)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                if let dismiss {
                    Button(AppLocalization.localized("Close"), systemImage: "xmark", action: dismiss)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 2)
                }
            }
            .frame(maxWidth: 320, alignment: .leading)
        }
        .task(id: detail ?? message) {
            let announcement = detail.map { "\(message) \($0)" } ?? message
            AccessibilityNotification.Announcement(announcement).post()
        }
    }

    private func noticeCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let content = content()
        return CatPanel {
            content
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
    }

    private var passwordPrompt: some View {
        noticeCard {
            VStack(alignment: .leading, spacing: 8) {
                Label(AppLocalization.localized("Archive Password"), systemImage: "lock")
                    .fontWeight(.medium)
                HStack(spacing: 8) {
                    SecureField(AppLocalization.localized("Password"), text: $password)
                        .textFieldStyle(.roundedBorder)
                        .focused($passwordFocused)
                        .onSubmit(unlock)
                    Button(AppLocalization.localized("Unlock"), action: unlock)
                        .buttonStyle(.borderedProminent)
                        .disabled(password.isEmpty)
                }
            }
            .frame(width: 320)
            .disabled(busy)
        }
        .onAppear { passwordFocused = true }
    }

    @ViewBuilder private var workspace: some View {
        if !model.loading && model.error == nil {
            HSplitView {
                contentsPanel
                    .frame(minWidth: 490, idealWidth: 620, maxWidth: .infinity, maxHeight: .infinity)
                if showsPreview {
                    previewPanel
                        .frame(minWidth: 320, idealWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else if let error = model.error, !model.loading {
            VStack(spacing: 16) {
                if model.needsPassword {
                    passwordPrompt
                    Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                    Text(appLocalized: "Unable to Open Archive").font(.title2.bold())
                    Text(error.components(separatedBy: .newlines).first ?? error)
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .lineLimit(3).textSelection(.enabled)
                }
                if !model.needsPassword && ArchiveFormat.suffix(for: model.url) == "zip" {
                    encodingPicker.fixedSize()
                }
                HStack {
                    if !model.needsPassword {
                        Button(AppLocalization.localized("Retry")) { model.reload() }
                            .buttonStyle(.borderedProminent)
                    }
                    if let openArchive {
                        Button(AppLocalization.localized("Open Archive…")) {
                            Task {
                                guard let url = await FileTool.openArchive.chooseFiles().first else { return }
                                if url.standardizedFileURL == model.url.standardizedFileURL { model.reload() }
                                else {
                                    openArchive(url)
                                    close()
                                }
                            }
                        }
                    }
                    Button(AppLocalization.localized("View Details…")) { showsErrorDetails = true }
                        .popover(isPresented: $showsErrorDetails) {
                            ScrollView {
                                Text(error).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(width: 420, height: 140).padding()
                        }
                }
            }
            .frame(maxWidth: 540)
            .task(id: error) { AccessibilityNotification.Announcement(error).post() }
        } else {
            Color.clear
        }
    }

    private var contentsPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker(AppLocalization.localized("Filter:"), selection: $model.filter) {
                    ForEach(ArchiveEntryFilter.allCases, id: \.self) { filter in
                        Text(appLocalized: filter.rawValue).tag(filter)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer(minLength: 4)
                if ArchiveFormat.suffix(for: model.url) == "zip" {
                    ViewThatFits(in: .horizontal) {
                        encodingPicker.fixedSize()
                        encodingPicker.labelsHidden()
                    }
                    .help(AppLocalization.localized("Filename Encoding"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            ArchiveOutlineView(model: model, expansionRequest: expansionRequest, expandAll: expandAll,
                               showsCreatedDate: showsCreatedDate, quickLook: openQuickLook)
                .overlay {
                    if model.outline.roots.isEmpty {
                        if model.isFiltering {
                            ContentUnavailableView {
                                Label(AppLocalization.localized("No matching items"), systemImage: "line.3.horizontal.decrease.circle")
                            } actions: {
                                Button(AppLocalization.localized("Show All")) { model.resetFilters() }
                            }
                        } else {
                            ContentUnavailableView(AppLocalization.localized("No Files"), systemImage: "folder")
                        }
                    }
                }
            Divider()
            contentsFooter
        }
    }

    private var viewOptions: some View {
        Menu {
            Button(AppLocalization.localized("Expand All"), systemImage: "chevron.down") {
                requestExpansion(true)
            }
            .disabled(model.outline.children.isEmpty)
            Button(AppLocalization.localized("Collapse All"), systemImage: "chevron.right") {
                requestExpansion(false)
            }
            .disabled(model.outline.children.isEmpty)
            Divider()
            Toggle(AppLocalization.localized("Date Created"), isOn: $showsCreatedDate)
        } label: {
            Label(AppLocalization.localized("View Options"), systemImage: "ellipsis.circle")
        }
        .help(AppLocalization.localized("View Options"))
        .disabled(model.error != nil || model.loading)
    }

    private func requestExpansion(_ expanded: Bool) {
        expandAll = expanded
        expansionRequest += 1
    }

    private var contentsFooter: some View {
        HStack(spacing: 10) {
            if model.isFiltering {
                Text(String(format: AppLocalization.localized("%lld matches out of %lld items"),
                            Int64(model.outline.roots.count), Int64(model.entries.count)))
            } else {
                Text(String(format: AppLocalization.localized("%lld files, %lld folders"), Int64(model.fileCount), Int64(model.folderCount)))
            }
            if !model.selectedIDs.isEmpty {
                Text(String(format: AppLocalization.localized("%lld selected"), Int64(model.selectedIDs.count)))
            }
            Spacer(minLength: 10)
            Text(String(format: AppLocalization.localized("Archive Size: %@"), fileSize(model.archiveSize)))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var previewPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(appLocalized: "File Preview")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(AppLocalization.localized("Quick Look"), systemImage: "eye", action: openQuickLook)
                    .disabled(!canQuickLook)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            if let entry = model.selectedEntry, !entry.isDirectory {
                previewFileInfo(entry)
                Divider()
            }
            preview
        }
        .background(.background)
    }

    private func previewFileInfo(_ entry: ArchiveEntry) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !entry.parent.isEmpty {
                    Text(entry.parent)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .help(entry.normalizedPath)
            Spacer(minLength: 8)
            Text(fileSize(entry.size))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.primary.opacity(0.025))
    }

    private var preview: some View {
        // Keep text and images contained when the split is resized or the selection changes.
        GeometryReader { geometry in
            previewContent
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
        }
    }

    @ViewBuilder private var previewContent: some View {
        if model.selectedIDs.count > 1 {
            ContentUnavailableView(String(format: AppLocalization.localized("%lld selected"), Int64(model.selectedIDs.count)),
                                   systemImage: "doc.on.doc")
        } else if model.outline.roots.isEmpty {
            Color.clear
        } else if !model.hasCurrentPreview {
            if !model.previewing && model.selectedEntry?.isDirectory != false {
                ContentUnavailableView(AppLocalization.localized("Select a File to Preview"), systemImage: "doc.text.magnifyingglass")
            }
        } else if let text = model.previewText {
            ArchiveTextPreview(text: text)
        } else if let image = model.previewImage {
            Image(nsImage: image).resizable().scaledToFit().padding(16)
                .accessibilityLabel(model.previewName ?? "")
        } else if model.previewURL != nil {
            ContentUnavailableView {
                Label(AppLocalization.localized("Quick Look"), systemImage: "eye")
            } description: {
                Text(appLocalized: "Open Quick Look to preview this file.")
            }
        }
    }

    private func openQuickLook() {
        guard canQuickLook else { return }
        quickLookURL = model.previewURL
    }

    private func fileSize(_ size: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private func unlock() {
        guard !busy, !password.isEmpty else { return }
        let value = password
        password = ""
        model.load(password: value)
        model.showPreview()
    }
}

/// NSTextView lays out the visible portion of large text previews on demand.
/// A single SwiftUI Text measures the entire file before drawing its first frame.
private struct ArchiveTextPreview: NSViewRepresentable {
    let text: String

    final class Coordinator { var text: String? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.drawsBackground = false
        let view = NSTextView(frame: .zero)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        view.textColor = .labelColor
        view.textContainerInset = NSSize(width: 10, height: 8)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.containerSize = view.maxSize
        view.textContainer?.widthTracksTextView = false
        view.layoutManager?.allowsNonContiguousLayout = true
        view.usesFindBar = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard context.coordinator.text != text, let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.text = text
        view.string = text
        view.scrollToBeginningOfDocument(nil)
    }
}
