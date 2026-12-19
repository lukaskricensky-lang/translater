#if os(macOS)
import SwiftUI

/// Quick manual lookup: a word plus an optional sentence; Enter translates.
struct ManualLookupView: View {
    let model: AppModel

    @ViewState private var word = ""
    @ViewState private var sentence = ""
    @FocusState private var focused: Field?

    private enum Field { case word, sentence }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 12))
                TextField("Word or phrase", text: $word)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .focused($focused, equals: .word)
                    .onSubmit(submit)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))

            TextField("Sentence it appeared in (optional)", text: $sentence, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .lineLimit(1...3)
                .focused($focused, equals: .sentence)
                .onSubmit(submit)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))

            HStack {
                Text("↩ to translate · Esc to close")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Translate", action: submit)
                    .buttonStyle(BoardButtonStyle(prominent: true))
                    .disabled(word.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .onAppear {
            DispatchQueue.main.async { focused = .word }
        }
    }

    private func submit() {
        guard !word.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.submitManualLookup(word: word, sentence: sentence)
        word = ""
        sentence = ""
    }
}
#endif
