import SwiftUI
import UIKit

/// A bounded, plain-text document editor. File access and verified writes
/// belong to TextFileService; this view owns the unsaved editing session.
struct TextFileEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var language
    @Environment(\.appTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let path: String
    var readOnly = false
    var containerPath: String?
    var bundleID: String?
    var onSave: () -> Void = {}

    @State private var original: TextFileSnapshot?
    @State private var text = ""
    @State private var editorRevision = UUID()
    @State private var encoding: TextFileEncoding = .utf8
    @State private var lineEnding: TextLineEnding = .preserve
    @State private var textIsDirty = false
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var isFormatting = false
    @State private var didRequestLoad = false
    @State private var loadRequestID = UUID()
    @State private var loadError: String?
    @State private var activeError: TextEditorAlert?
    @State private var showUnsavedPrompt = false
    @State private var showFormattingOptions = false
    @State private var pendingFormatting: ((String) -> String)?
    @State private var keyboardDismissID = UUID()
    @State private var statistics: TextEditorStatistics?
    @State private var statisticsRequestID = UUID()
    @State private var statisticsWork: DispatchWorkItem?

    private var isDirty: Bool {
        guard !readOnly, let original else { return false }
        return textIsDirty || encoding != original.encoding || lineEnding != .preserve
    }

    private var isWorking: Bool { isLoading || isSaving || isFormatting }

    var body: some View {
        Group {
            if isLoading {
                GlassProgressHUD(title: language.text("texteditor.loading"), showBackdrop: false)
            } else if let loadError {
                loadFailure(loadError)
            } else {
                PlainTextDocumentView(
                    text: $text,
                    isEditable: !readOnly && !isWorking,
                    accessibilityLabel: language.text("texteditor.editor_label"),
                    doneTitle: language.text("common.done"),
                    accentColor: theme.preset.dynamicAccentUIColor,
                    documentRevision: editorRevision,
                    keyboardDismissID: keyboardDismissID,
                    onTextChange: documentDidChange,
                    onInputRejected: {
                        activeError = TextEditorAlert(message: language.errorText(TextFileError.tooLarge))
                    }
                )
                .background(theme.surfaceBackground)
                .frame(maxWidth: 1040)
                .frame(maxWidth: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    documentFooter
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.canvasBackground)
        .navigationTitle(URL(fileURLWithPath: path).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isDirty || isSaving || isFormatting)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(action: requestClose) {
                    Text(language.text("texteditor.close"))
                        .frame(minHeight: 44)
                }
                .disabled(isSaving || isFormatting)
                .confirmationDialog(
                    language.text("texteditor.unsaved_title"),
                    isPresented: $showUnsavedPrompt,
                    titleVisibility: .visible
                ) {
                    Button(language.text("texteditor.save_changes")) {
                        save(closeAfterSaving: true)
                    }
                    Button(language.text("texteditor.discard_changes"), role: .destructive) {
                        dismiss()
                    }
                    Button(language.text("common.cancel"), role: .cancel) {}
                } message: {
                    Text(language.text("texteditor.unsaved_message"))
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                if !readOnly {
                    Button { save(closeAfterSaving: false) } label: {
                        Group {
                            if isSaving {
                                ProgressView()
                            } else {
                                Text(language.text("texteditor.save"))
                                    .fontWeight(.semibold)
                            }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(!isDirty || isWorking || original == nil)
                    .accessibilityLabel(language.text("texteditor.save"))
                }
            }
        }
        .alert(item: $activeError) { error in
            Alert(
                title: Text(language.text("texteditor.error")),
                message: Text(error.message),
                dismissButton: .default(Text(language.text("common.done")))
            )
        }
        .sheet(isPresented: $showFormattingOptions, onDismiss: applyQueuedFormatting) {
            formattingOptions
        }
        .onAppear {
            if !didRequestLoad {
                didRequestLoad = true
                load()
            } else if original != nil {
                scheduleStatistics(for: text)
            }
        }
        .onDisappear {
            loadRequestID = UUID()
            // A retained editor may appear again after this request was
            // invalidated. Let it restart instead of keeping a stale HUD.
            if isLoading { didRequestLoad = false }
            statisticsRequestID = UUID()
            statisticsWork?.cancel()
            statisticsWork = nil
        }
    }

    private func loadFailure(_ message: String) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(language.text("texteditor.error"))
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button(language.text("texteditor.retry"), action: load)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .padding(24)
        }
    }

    private var documentFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Label {
                    Text(language.text(statusKey))
                } icon: {
                    if isSaving || isFormatting {
                        ProgressView()
                    } else {
                        Image(systemName: readOnly ? "lock" : (isDirty ? "pencil.circle" : "checkmark.circle"))
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                if !readOnly {
                    Button {
                        keyboardDismissID = UUID()
                        showFormattingOptions = true
                    } label: {
                        if dynamicTypeSize.isAccessibilitySize {
                            Image(systemName: "textformat")
                                .frame(minWidth: 44, minHeight: 44)
                        } else {
                            Label(language.text("texteditor.format"), systemImage: "textformat")
                                .frame(minHeight: 44)
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(isWorking)
                    .accessibilityLabel(language.text("texteditor.format"))
                }
            }
            if let statistics {
                Text(language.text("texteditor.statistics", Int64(statistics.words), Int64(statistics.lines)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: 1040, alignment: .leading)
        .frame(maxWidth: .infinity)
        .background(theme.surfaceBackground)
        .overlay(alignment: .top) { Divider() }
    }

    private var statusKey: String {
        if readOnly { return "texteditor.read_only" }
        if isSaving { return "texteditor.saving" }
        if isFormatting { return "texteditor.formatting" }
        return isDirty ? "texteditor.modified" : "texteditor.saved"
    }

    private var formattingOptions: some View {
        AppNavigationView {
            Form {
                Section {
                    Picker(language.text("texteditor.encoding"), selection: $encoding) {
                        ForEach(TextFileEncoding.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    Picker(language.text("texteditor.line_endings"), selection: $lineEnding) {
                        ForEach(TextLineEnding.allCases) { option in
                            Text(option == .preserve ? language.text("texteditor.line_endings.preserve") : option.title)
                                .tag(option)
                        }
                    }
                }
                Section {
                    Button {
                        applyFormatting { TextFileService.trimTrailingWhitespace($0) }
                    } label: {
                        Label(language.text("texteditor.trim_whitespace"), systemImage: "text.alignleft")
                            .frame(minHeight: 44)
                    }
                    Button {
                        applyFormatting { TextFileService.replaceTabs($0, spaces: 4) }
                    } label: {
                        Label(language.text("texteditor.replace_tabs"), systemImage: "arrow.right.to.line")
                            .frame(minHeight: 44)
                    }
                } footer: {
                    Text(language.text("texteditor.format_footer"))
                }
            }
            .disabled(readOnly || isWorking)
            .appGroupedFormStyle()
            .appScrollContentBackgroundHidden()
            .background(theme.canvasBackground)
            .navigationTitle(language.text("texteditor.format_options"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showFormattingOptions = false } label: {
                        Text(language.text("common.done"))
                            .fontWeight(.semibold)
                            .frame(minHeight: 44)
                    }
                    .disabled(isFormatting)
                }
            }
        }
        .tint(theme.accent)
    }

    private func requestClose() {
        guard !isSaving, !isFormatting else { return }
        keyboardDismissID = UUID()
        if isDirty {
            showUnsavedPrompt = true
        } else {
            dismiss()
        }
    }

    private func load() {
        guard original == nil else { return }
        isLoading = true
        loadError = nil
        let requestID = UUID()
        loadRequestID = requestID
        let url = URL(fileURLWithPath: path)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let snapshot = try TextFileService.load(from: url)
                DispatchQueue.main.async {
                    guard loadRequestID == requestID else { return }
                    original = snapshot
                    text = snapshot.text
                    editorRevision = UUID()
                    encoding = snapshot.encoding
                    lineEnding = .preserve
                    textIsDirty = false
                    isLoading = false
                    scheduleStatistics(for: snapshot.text)
                }
            } catch {
                DispatchQueue.main.async {
                    guard loadRequestID == requestID else { return }
                    loadError = language.errorText(error)
                    isLoading = false
                }
            }
        }
    }

    private func documentDidChange(_ value: String) {
        guard !readOnly, !isSaving, !isFormatting, original != nil else { return }
        // Mark changes immediately so a quick Close cannot discard a draft.
        // The debounced worker checks exact equality (including Unicode code
        // units) to clear this flag after an undo, off the typing path.
        textIsDirty = true
        scheduleStatistics(for: value)
    }

    private func applyFormatting(_ transform: @escaping (String) -> String) {
        guard !readOnly, !isWorking, original != nil else { return }
        keyboardDismissID = UUID()
        isFormatting = true
        pendingFormatting = transform
        showFormattingOptions = false
    }

    private func applyQueuedFormatting() {
        guard let transform = pendingFormatting else { return }
        pendingFormatting = nil
        // Begin after the options sheet finishes dismissing so any error
        // alert has an available presentation controller.
        let input = text
        DispatchQueue.global(qos: .userInitiated).async {
            let result = transform(input)
            guard result.utf16.count <= TextFileService.maximumBytes else {
                DispatchQueue.main.async {
                    isFormatting = false
                    activeError = TextEditorAlert(message: language.errorText(TextFileError.tooLarge))
                }
                return
            }
            DispatchQueue.main.async {
                text = result
                editorRevision = UUID()
                isFormatting = false
                documentDidChange(result)
            }
        }
    }

    private func save(closeAfterSaving: Bool) {
        guard !readOnly, !isWorking, isDirty, let original else { return }
        keyboardDismissID = UUID()
        isSaving = true
        let input = text
        let chosenEncoding = encoding
        let chosenLineEnding = lineEnding
        let url = URL(fileURLWithPath: path)
        let containerPath = containerPath
        let bundleID = bundleID
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let saved = try TextFileService.save(
                    text: input,
                    encoding: chosenEncoding,
                    lineEnding: chosenLineEnding,
                    original: original,
                    to: url,
                    containerPath: containerPath,
                    bundleID: bundleID
                )
                DispatchQueue.main.async {
                    self.original = saved
                    text = saved.text
                    editorRevision = UUID()
                    encoding = saved.encoding
                    lineEnding = .preserve
                    textIsDirty = false
                    isSaving = false
                    scheduleStatistics(for: saved.text)
                    onSave()
                    if closeAfterSaving { dismiss() }
                }
            } catch {
                DispatchQueue.main.async {
                    // Keep the original snapshot and complete draft intact
                    // so a failed or conflicted save cannot discard edits.
                    isSaving = false
                    activeError = TextEditorAlert(message: language.errorText(error))
                }
            }
        }
    }

    private func scheduleStatistics(for value: String) {
        statisticsWork?.cancel()
        let requestID = UUID()
        statisticsRequestID = requestID
        let baseline = original?.text
        let work = DispatchWorkItem {
            let result = TextEditorStatistics(text: value)
            let matchesOriginal = baseline.map { value.utf8.elementsEqual($0.utf8) } ?? true
            DispatchQueue.main.async {
                guard statisticsRequestID == requestID else { return }
                statistics = result
                textIsDirty = !matchesOriginal
                statisticsWork = nil
            }
        }
        statisticsWork = work
        // Count once after typing pauses, off the main thread. Never scan a
        // multi-megabyte document from a SwiftUI body calculation.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6, execute: work)
    }
}

private struct TextEditorAlert: Identifiable {
    let id = UUID()
    let message: String
}

private struct TextEditorStatistics {
    let words: Int
    let lines: Int

    init(text: String) {
        var wordCount = 0
        var lineCount = 1
        var inWord = false
        var previousWasCR = false
        let whitespace = CharacterSet.whitespacesAndNewlines
        for scalar in text.unicodeScalars {
            let isWhitespace = whitespace.contains(scalar)
            if !isWhitespace && !inWord { wordCount += 1 }
            inWord = !isWhitespace
            if scalar.value == 13 || (scalar.value == 10 && !previousWasCR) {
                lineCount += 1
            }
            previousWasCR = scalar.value == 13
        }
        words = wordCount
        lines = lineCount
    }
}

/// UIKit supplies predictable plain-text input, selection, undo and keyboard
/// dismissal without smart punctuation changing configuration file contents.
private struct PlainTextDocumentView: UIViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    let accessibilityLabel: String
    let doneTitle: String
    let accentColor: UIColor
    let documentRevision: UUID
    let keyboardDismissID: UUID
    let onTextChange: (String) -> Void
    let onInputRejected: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(frame: .zero)
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textColor = .label
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .monospacedSystemFont(ofSize: 17, weight: .regular)
        )
        view.adjustsFontForContentSizeCategory = true
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.allowsEditingTextAttributes = false
        view.isSelectable = true
        view.keyboardDismissMode = .interactive
        view.alwaysBounceVertical = true
        view.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 20, right: 16)
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.widthTracksTextView = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.textView = view
        if isEditable {
            let toolbar = UIToolbar()
            toolbar.items = [
                UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
                UIBarButtonItem(title: doneTitle, style: .done, target: context.coordinator, action: #selector(Coordinator.dismissKeyboard))
            ]
            toolbar.sizeToFit()
            view.inputAccessoryView = toolbar
            context.coordinator.keyboardToolbar = toolbar
        }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastDocumentRevision != documentRevision {
            if !context.coordinator.lastTextMatches(text) {
                let selection = view.selectedRange
                view.text = text
                context.coordinator.lastText = text
                let length = (text as NSString).length
                let location = min(selection.location, length)
                view.selectedRange = NSRange(location: location, length: min(selection.length, length - location))
            }
            context.coordinator.lastDocumentRevision = documentRevision
        }
        view.isEditable = isEditable
        view.accessibilityLabel = accessibilityLabel
        view.tintColor = accentColor
        context.coordinator.keyboardToolbar?.items?.last?.title = doneTitle
        if !isEditable || context.coordinator.lastKeyboardDismissID != keyboardDismissID {
            view.resignFirstResponder()
        }
        context.coordinator.lastKeyboardDismissID = keyboardDismissID
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: PlainTextDocumentView
        var lastText: String?
        var lastDocumentRevision: UUID?
        var lastKeyboardDismissID: UUID?
        weak var textView: UITextView?
        weak var keyboardToolbar: UIToolbar?

        init(_ parent: PlainTextDocumentView) { self.parent = parent }

        func lastTextMatches(_ text: String) -> Bool {
            guard let lastText else { return false }
            // Called only for load/format/save revisions, never each keystroke.
            return lastText == text && lastText.utf8.elementsEqual(text.utf8)
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText replacement: String
        ) -> Bool {
            guard parent.isEditable else { return false }
            let currentLength = ((textView.text ?? "") as NSString).length
            guard range.location <= currentLength, range.length <= currentLength - range.location else { return false }
            let resultingLength = currentLength - range.length + (replacement as NSString).length
            // Match the service's pre-allocation bound without re-encoding
            // the full document on every key press or accepting huge pastes.
            guard resultingLength <= TextFileService.maximumBytes else {
                parent.onInputRejected()
                return false
            }
            return true
        }

        func textViewDidChange(_ textView: UITextView) {
            guard parent.isEditable else { return }
            let value = textView.text ?? ""
            lastText = value
            parent.text = value
            parent.onTextChange(value)
        }

        @objc func dismissKeyboard() {
            textView?.resignFirstResponder()
        }
    }
}
