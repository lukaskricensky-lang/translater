import ImageIO
import PhotosUI
import SwiftUI
import TranslaterCore
import UIKit
import Vision

/// The active translation screen.
///
/// By design it has NO language picker: words are translated from the auto-detected source
/// language into `settings.targetLanguage`, which is chosen once in onboarding or in Settings.
struct TranslateReaderView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case word = "Word"
        case reader = "Reader"
        case screenshot = "Screenshot"
        var id: Self { self }
    }

    private enum Field { case word, context, reader }

    @Environment(AppState.self) private var app

    @State private var mode: Mode = .word
    @State private var word = ""
    @State private var context = ""
    @State private var readerDraft = ""
    @State private var readerText: String?
    @State private var selectedTokenID: Int?

    @State private var photoItem: PhotosPickerItem?
    @State private var screenshot: RecognizedScreenshot?
    @State private var isRecognizing = false
    @State private var ocrError: String?
    @State private var selectedBox: WordBox?

    @FocusState private var focus: Field?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        directionLabel
                        Picker("Input", selection: $mode) {
                            ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)

                        switch mode {
                        case .word: wordPanel
                        case .reader: readerPanel
                        case .screenshot: screenshotPanel
                        }

                        if let result = app.session.result {
                            ResultCardView(
                                result: result,
                                isSaved: app.isSaved(result.payload),
                                onToggleSave: {
                                    guard let payload = result.payload else { return }
                                    Task { await app.toggleSave(payload) }
                                },
                                onCancel: { app.session.cancel() },
                                onRetry: {
                                    app.translate(word: result.word, context: result.contextSentence, contextType: result.contextType)
                                }
                            )
                            .id("result")
                        } else {
                            emptyState
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                    .animation(.smooth(duration: 0.3), value: mode)
                    .animation(.smooth(duration: 0.3), value: app.session.result?.id)
                }
                .onChange(of: app.session.result?.id) { _, newValue in
                    guard newValue != nil, mode != .word else { return }
                    withAnimation(.smooth) { proxy.scrollTo("result", anchor: .top) }
                }
            }
            .background(Color(.systemGroupedBackground))
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Translate")
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await recognize(item) }
        }
    }

    // MARK: - Header (read-only — not a control)

    private var directionLabel: some View {
        HStack(spacing: 6) {
            Text("Auto-detect").foregroundStyle(.secondary)
            Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
            Text(app.targetLanguage).fontWeight(.semibold)
        }
        .font(.footnote)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.fill.tertiary, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Translating into \(app.targetLanguage). Change it in Settings.")
    }

    // MARK: - Word + optional context

    private var wordPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Word or phrase").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                TextField("e.g. pulled it off", text: $word)
                    .font(.title2.weight(.semibold))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focus, equals: .word)
                    .onSubmit(lookupWord)
            }
            .padding(16)
            Divider().padding(.leading, 16)
            VStack(alignment: .leading, spacing: 4) {
                Text("Context sentence (optional)").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                TextField("Paste the sentence for a contextual meaning", text: $context, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focus, equals: .context)
            }
            .padding(16)
            Button(action: lookupWord) {
                Text("Translate").font(.headline).frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.monochromeProminent(.rounded(12)))
            .controlSize(.large)
            .disabled(word.trimmingCharacters(in: .whitespaces).isEmpty)
            .padding([.horizontal, .bottom], 16)
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func lookupWord() {
        focus = nil
        app.translate(word: word, context: context, contextType: .manual)
    }

    // MARK: - Tap-any-word reader

    @ViewBuilder
    private var readerPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let readerText {
                HStack {
                    Text("Tap any word").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Edit text") {
                        self.readerText = nil
                        selectedTokenID = nil
                        focus = .reader
                    }
                    .font(.footnote.weight(.semibold))
                }
                ReaderTokensView(text: readerText, selectedTokenID: selectedTokenID) { token, word, sentence in
                    selectedTokenID = token.id
                    app.translate(word: word, context: sentence, contextType: .manual)
                }
            } else {
                Text("Subtitle, sentence or paragraph").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                TextField("Paste a subtitle block or an article sentence, then tap any word.", text: $readerDraft, axis: .vertical)
                    .lineLimit(4...10)
                    .focused($focus, equals: .reader)
                HStack {
                    Button {
                        if let pasted = UIPasteboard.general.string { readerDraft = pasted }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    Spacer()
                    Button("Read") {
                        let trimmed = readerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        focus = nil
                        readerText = trimmed
                    }
                    .buttonStyle(.monochromeProminent(.capsule))
                    .disabled(readerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Screenshot OCR

    @ViewBuilder
    private var screenshotPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let screenshot {
                HStack {
                    Text("Tap any word in the screenshot").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Text("Change").font(.footnote.weight(.semibold))
                    }
                }
                ScreenshotTapView(screenshot: screenshot, selectedBox: selectedBox) { point in
                    tapScreenshot(at: point, in: screenshot)
                }
                if screenshot.boxes.isEmpty {
                    Label("No text found in this image.", systemImage: "text.viewfinder")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Button {
                        readerDraft = screenshot.fullText
                        readerText = screenshot.fullText
                        selectedTokenID = nil
                        mode = .reader
                    } label: {
                        Label("Open recognized text in Reader", systemImage: "text.alignleft")
                            .font(.footnote.weight(.semibold))
                    }
                }
            } else {
                let recognizing = isRecognizing // PhotosPicker's label closure is not main-actor isolated
                PhotosPicker(selection: $photoItem, matching: .images) {
                    VStack(spacing: 10) {
                        if recognizing {
                            ProgressView()
                            Text("Reading text…").font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            Image(systemName: "photo.badge.magnifyingglass")
                                .font(.system(size: 34))
                                .foregroundStyle(Color.accentColor)
                            Text("Choose a screenshot").font(.headline)
                            Text("Pause a video, take a screenshot, then tap any subtitle word.")
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 170)
                    .background {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    }
                }
                .buttonStyle(.plain)
                .disabled(isRecognizing)
            }
            if let ocrError {
                Label(ocrError, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func recognize(_ item: PhotosPickerItem) async {
        isRecognizing = true
        ocrError = nil
        selectedBox = nil
        defer { isRecognizing = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                throw ScreenshotTextRecognizer.Failure.unreadableImage
            }
            let boxes = try await ScreenshotTextRecognizer.recognizeWords(in: data)
            withAnimation(.smooth) {
                screenshot = RecognizedScreenshot(image: image, boxes: boxes)
            }
        } catch {
            ocrError = error.localizedDescription
        }
    }

    private func tapScreenshot(at point: TranslaterCore.NormalizedPoint, in screenshot: RecognizedScreenshot) {
        guard let box = TextGeometry.pickWord(at: point, in: screenshot.boxes) else { return }
        let word = TextGeometry.cleanWord(box.text)
        guard !word.isEmpty else { return }
        selectedBox = box
        let sentence = TextGeometry.extractSubtitleSentence(boxes: screenshot.boxes, target: box)
        app.translate(word: word, context: sentence == word ? "" : sentence, contextType: .ocr)
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text("Aa")
                .font(.system(size: 28, weight: .semibold, design: .serif))
                .foregroundStyle(Color.accentColor)
                .frame(width: 64, height: 64)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Text("Look up a word, paste a sentence into the Reader, or pick a screenshot — then tap any word to see what it means right there.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }
}

// MARK: - Screenshot model & tap surface

struct RecognizedScreenshot {
    let image: UIImage
    let boxes: [WordBox]

    /// Boxes in reading order, joined into lines, for the "open in Reader" shortcut.
    var fullText: String {
        let sorted = boxes.sorted { lhs, rhs in
            abs(lhs.rect.midY - rhs.rect.midY) > lhs.rect.height * 0.5 ? lhs.rect.midY < rhs.rect.midY : lhs.rect.minX < rhs.rect.minX
        }
        var lines: [[WordBox]] = []
        for box in sorted {
            if let last = lines.last?.last, abs(last.rect.midY - box.rect.midY) <= last.rect.height * 0.5 {
                lines[lines.count - 1].append(box)
            } else {
                lines.append([box])
            }
        }
        return lines.map { $0.map(\.text).joined(separator: " ") }.joined(separator: "\n")
    }
}

private struct ScreenshotTapView: View {
    let screenshot: RecognizedScreenshot
    let selectedBox: WordBox?
    let onTap: (TranslaterCore.NormalizedPoint) -> Void

    var body: some View {
        Image(uiImage: screenshot.image)
            .resizable()
            .scaledToFit()
            .overlay {
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(screenshot.boxes.enumerated()), id: \.offset) { _, box in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.white.opacity(0.12))
                                .frame(width: geo.size.width * box.rect.width, height: geo.size.height * box.rect.height)
                                .position(x: geo.size.width * box.rect.midX, y: geo.size.height * box.rect.midY)
                        }
                        if let selectedBox {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.accentColor.opacity(0.28))
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                .frame(width: geo.size.width * selectedBox.rect.width + 6, height: geo.size.height * selectedBox.rect.height + 4)
                                .position(x: geo.size.width * selectedBox.rect.midX, y: geo.size.height * selectedBox.rect.midY)
                                .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        onTap(TranslaterCore.NormalizedPoint(x: location.x / geo.size.width, y: location.y / geo.size.height))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .animation(.snappy(duration: 0.2), value: selectedBox)
            .accessibilityLabel("Screenshot. Tap a word to translate it.")
    }
}

// MARK: - Vision OCR

enum ScreenshotTextRecognizer {
    enum Failure: LocalizedError {
        case unreadableImage
        var errorDescription: String? { "This image could not be read." }
    }

    /// Runs `VNRecognizeTextRequest` off the main actor and returns word boxes in top-left
    /// normalized coordinates (via `TextGeometry.visionToTopLeft`), ready for `TextGeometry.pickWord`.
    static func recognizeWords(in imageData: Data) async throws -> [WordBox] {
        try await Task.detached(priority: .userInitiated) {
            try recognizeWordsSync(in: imageData)
        }.value
    }

    private static func recognizeWordsSync(in imageData: Data) throws -> [WordBox] {
        guard let image = UIImage(data: imageData), let cgImage = image.cgImage else {
            throw Failure.unreadableImage
        }

        let orientation = cgOrientation(image.imageOrientation)
        let accurate = try recognizeWords(in: cgImage, orientation: orientation, level: .accurate)
        if !accurate.isEmpty {
            return accurate
        }
        return try recognizeWords(in: cgImage, orientation: orientation, level: .fast)
    }

    private static func recognizeWords(
        in cgImage: CGImage,
        orientation: CGImagePropertyOrientation,
        level: VNRequestTextRecognitionLevel
    ) throws -> [WordBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try handler.perform([request])

        var boxes: [WordBox] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let line = candidate.string
            line.enumerateSubstrings(in: line.startIndex..<line.endIndex, options: .byWords) { substring, range, _, _ in
                guard let substring, let wordBox = try? candidate.boundingBox(for: range) else { return }
                boxes.append(
                    WordBox(
                        text: substring,
                        rect: TextGeometry.visionToTopLeft(wordBox.boundingBox),
                        confidence: candidate.confidence
                    )
                )
            }
        }
        return boxes
    }

    private static func cgOrientation(_ orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
    }
}
