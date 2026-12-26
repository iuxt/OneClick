import AppKit
import QuickLook
import SwiftUI

struct ArchiveBrowserView: View {
    @ObservedObject var model: ArchiveBrowserModel
    let close: () -> Void
    @State private var password = ""
    @FocusState private var passwordFocused: Bool
    @State private var quickLookURL: URL?
    @State private var previewProgressVisible = false
    @State private var showsPreview = true
    @State private var expandAll = false
    @State private var expansionRequest = 0
    @State private var showsCreatedDate = false

    private var busy: Bool { model.loading || model.extracting || model.dragExtracting || model.verifying }
    private var canQuickLook: Bool {
        model.previewURL != nil && !model.previewing && !model.loading && model.error == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if ArchiveFormat.suffix(for: model.url) == "zip" {
                HStack {
                    Picker(AppLocalization.localized("Filename Encoding"), selection: Binding(
                        get: { model.encoding }, set: model.changeEncoding
                    )) {
                        ForEach(ArchiveNameEncoding.allCases, id: \.self) { encoding in
                            Text(encoding.title).tag(encoding)
                        }
                    }
                    .fixedSize()
                    .disabled(busy)
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
            }
            Divider()
            workspace
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.primary.opacity(0.025))
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottomTrailing) {
            VStack(alignment: .trailing, spacing: 8) {
                archiveNotice
                if model.error == nil { previewNotice }
                if model.needsPassword { passwordPrompt }
            }
            .padding(24)
        }
        .buttonStyle(.bordered)
        .task { model.load() }
        .task(id: model.previewing) {
            previewProgressVisible = false
            guard model.previewing else { return }
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { return }
            previewProgressVisible = true
        }
        .onChange(of: model.selection) { model.showPreview() }
        .quickLookPreview($quickLookURL)
        .onChange(of: model.loading) { if model.loading { quickLookURL = nil } }
    }

    private var header: some View {
        HStack(spacing: 14) {
            CatHeaderIcon(symbol: "archivebox", color: .orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.url.lastPathComponent)
                    .font(.system(size: 24, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                Text(model.url.deletingLastPathComponent().path)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .help(model.url.path)
            Spacer(minLength: 16)
            Button(AppLocalization.localized("Verify Archive"), systemImage: "checkmark.shield") { model.verify() }
                .disabled(busy)
            Button(AppLocalization.localized("Extract Selected…"), systemImage: "square.and.arrow.down") {
                Task {
                    let panel = NSOpenPanel()
                    panel.title = AppLocalization.localized("Extract Selected…")
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    panel.directoryURL = model.url.deletingLastPathComponent()
                    if await panel.begin() == .OK, let folder = panel.url { model.extractSelected(into: folder) }
                }
            }
            .disabled(busy || model.error != nil || model.selectedIDs.isEmpty)
            Button(AppLocalization.localized("Extract All…"), systemImage: "archivebox") { model.extract(closeWindow: close) }
                .buttonStyle(.borderedProminent)
                .disabled(busy || model.error != nil)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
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
        } else if let error = model.error {
            let retry: (() -> Void)? = model.needsPassword ? nil : { model.reload() }
            resultNotice(AppLocalization.localized("Unable to Open Archive"), detail: error, retry: retry)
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
                              dismiss: (() -> Void)? = nil, retry: (() -> Void)? = nil) -> some View {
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
                    if let retry {
                        Button(AppLocalization.localized("Retry"), action: retry)
                            .controlSize(.small)
                            .padding(.top, 4)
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
            ArchiveBrowserSplitView(showsPreview: showsPreview) {
                contentsPanel
            } preview: {
                previewPanel
            }
        } else {
            Color.clear
        }
    }

    private var contentsPanel: some View {
        CatPanel {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Text(appLocalized: "Archive Contents")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 4)
                        if !showsPreview { quickLookButton }
                        Button(AppLocalization.localized("Refresh"), systemImage: "arrow.clockwise") { model.reload() }
                            .labelStyle(.iconOnly)
                            .help(AppLocalization.localized("Refresh"))
                            .disabled(busy)
                        viewOptions
                        Button(AppLocalization.localized(showsPreview ? "Hide Preview" : "Show Preview"), systemImage: "sidebar.right") {
                            showsPreview.toggle()
                        }
                        .labelStyle(.iconOnly)
                        .help(AppLocalization.localized(showsPreview ? "Hide Preview" : "Show Preview"))
                    }

                    HStack(spacing: 8) {
                        searchField
                        Picker(AppLocalization.localized("Filter:"), selection: $model.filter) {
                            ForEach(ArchiveEntryFilter.allCases, id: \.self) { filter in
                                Text(appLocalized: filter.rawValue).tag(filter)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                Divider()

                ArchiveOutlineView(model: model, expansionRequest: expansionRequest, expandAll: expandAll,
                                   showsCreatedDate: showsCreatedDate, quickLook: openQuickLook)
                    .overlay {
                        if model.outline.roots.isEmpty {
                            if model.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                ContentUnavailableView(AppLocalization.localized("No Files"), systemImage: "folder")
                            } else {
                                ContentUnavailableView.search(text: model.search)
                            }
                        }
                    }

                Divider()
                contentsFooter
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(AppLocalization.localized("Search Archive"), text: $model.search)
                .textFieldStyle(.plain)
            if !model.search.isEmpty {
                Button(AppLocalization.localized("Clear Search"), systemImage: "xmark.circle.fill") { model.search = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 27)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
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
            Image(systemName: "ellipsis")
                .frame(width: 18, height: 18)
                .accessibilityLabel(AppLocalization.localized("View Options"))
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help(AppLocalization.localized("View Options"))
    }

    private func requestExpansion(_ expanded: Bool) {
        expandAll = expanded
        expansionRequest += 1
    }

    private var contentsFooter: some View {
        HStack(spacing: 10) {
            Text(String(format: AppLocalization.localized("%lld files, %lld folders"), Int64(model.fileCount), Int64(model.folderCount)))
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
        CatPanel {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text(appLocalized: "File Preview")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    quickLookButton
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                Divider()
                if let entry = model.selectedEntry, !entry.isDirectory {
                    previewFileInfo(entry)
                    Divider()
                }
                preview
            }
        }
    }

    private var quickLookButton: some View {
        Button(AppLocalization.localized("Quick Look"), systemImage: "eye", action: openQuickLook)
            .disabled(!canQuickLook)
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
        } else if !model.previewing && model.selectedEntry?.isDirectory != false {
            ContentUnavailableView(AppLocalization.localized("Select a File to Preview"), systemImage: "doc.text.magnifyingglass")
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

private struct ArchiveBrowserSplitView<Contents: View, Preview: View>: View {
    let showsPreview: Bool
    @ViewBuilder var contents: () -> Contents
    @ViewBuilder var preview: () -> Preview
    @State private var contentsFraction: CGFloat = 0.5
    @State private var hoveringDivider = false
    @GestureState private var dragOffset: CGFloat = 0
    private let dividerWidth: CGFloat = 12

    var body: some View {
        GeometryReader { geometry in
            let available = max(1, geometry.size.width - dividerWidth)
            let baseWidth = clampedContentsWidth(available * contentsFraction, available: available)
            let contentsWidth = clampedContentsWidth(baseWidth + dragOffset, available: available)

            HStack(spacing: 0) {
                contents()
                    .frame(width: showsPreview ? contentsWidth : geometry.size.width)

                if showsPreview {
                    divider(width: baseWidth, available: available)
                    preview()
                        .frame(width: available - contentsWidth)
                }
            }
            .frame(height: geometry.size.height)
        }
        .onChange(of: showsPreview) { if !showsPreview { hoveringDivider = false } }
    }

    private func divider(width: CGFloat, available: CGFloat) -> some View {
        Rectangle()
            .fill(hoveringDivider || dragOffset != 0 ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.18))
            .frame(width: 1)
            .frame(width: dividerWidth)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .pointerStyle(.columnResize)
            .onHover { hoveringDivider = $0 }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($dragOffset) { value, offset, _ in offset = value.translation.width }
                    .onEnded { value in resize(to: width + value.translation.width, available: available) }
            )
            .accessibilityLabel(AppLocalization.localized("Resize Preview"))
            .accessibilityValue(Text(1 - width / available, format: .percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: resize(to: width - 32, available: available)
                case .decrement: resize(to: width + 32, available: available)
                @unknown default: break
                }
            }
    }

    private func resize(to width: CGFloat, available: CGFloat) {
        contentsFraction = clampedContentsWidth(width, available: available) / available
    }

    private func clampedContentsWidth(_ width: CGFloat, available: CGFloat) -> CGFloat {
        min(max(490, width), max(0, available - 320))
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
