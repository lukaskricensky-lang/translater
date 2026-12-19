#if os(macOS)
import SwiftUI

/// Searchable target-language list plus a free-form "any language" field.
/// Used ONLY by onboarding and the Settings window — never on the translation board.
struct TargetLanguageChooser: View {
    @Binding var selection: String
    var listHeight: CGFloat = 220

    @ViewState private var query = ""
    @ViewState private var custom = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
                TextField("Search 35+ languages", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(LanguageCatalog.search(query)) { language in
                        LanguageRow(language: language, isSelected: isSelected(language)) {
                            selection = language.name
                            custom = ""
                        }
                    }
                    if LanguageCatalog.search(query).isEmpty {
                        Button {
                            selection = query.trimmingCharacters(in: .whitespaces)
                        } label: {
                            Label("Use “\(query.trimmingCharacters(in: .whitespaces))”", systemImage: "plus.circle")
                                .font(.system(size: 12.5))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: listHeight)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))

            HStack(spacing: 6) {
                Image(systemName: "character.bubble").foregroundStyle(.secondary).font(.system(size: 11))
                TextField("Any other language…", text: $custom)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .onSubmit(applyCustom)
                if !custom.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Use", action: applyCustom)
                        .buttonStyle(BoardButtonStyle(prominent: true))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
        }
        .onAppear {
            if LanguageCatalog.option(named: selection) == nil { custom = selection }
        }
    }

    private func isSelected(_ language: LanguageOption) -> Bool {
        language.name.caseInsensitiveCompare(selection) == .orderedSame
    }

    private func applyCustom() {
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        selection = LanguageCatalog.option(named: trimmed)?.name ?? trimmed
    }
}

private struct LanguageRow: View {
    let language: LanguageOption
    let isSelected: Bool
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(language.name).font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                Text(language.nativeName).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Brand.accent)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Brand.tintStrong : Color.primary.opacity(hovering ? 0.06 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
#endif
