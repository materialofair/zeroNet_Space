import SwiftUI

extension FolderAppearance.Tint {
    func color(for module: FolderModule) -> Color {
        switch self {
        case .automatic: module.protectionColor
        case .blue: .blue
        case .teal: .teal
        case .violet: .purple
        case .orange: .orange
        case .rose: .pink
        case .green: .green
        }
    }

    var name: String {
        switch self {
        case .automatic: String(localized: "folders.default")
        case .blue: String(localized: "folders.blue")
        case .teal: String(localized: "folders.teal")
        case .violet: String(localized: "folders.violet")
        case .orange: String(localized: "folders.orange")
        case .rose: String(localized: "folders.rose")
        case .green: String(localized: "folders.green")
        }
    }
}

extension FolderAppearance.Symbol {
    func icon(for module: FolderModule) -> String {
        switch self {
        case .automatic: module.protectionIcon
        case .heart: "heart.fill"
        case .home: "house.fill"
        case .travel: "airplane"
        case .work: "briefcase.fill"
        case .study: "graduationcap.fill"
        case .star: "star.fill"
        case .receipt: "ticket.fill"
        }
    }
}

struct FolderAppearanceEditor: View {
    let name: String
    let module: FolderModule
    @State var appearance: FolderAppearance
    let save: (FolderAppearance) -> Void
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 46), spacing: 6)]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        FolderBadge(module: module, appearance: appearance)
                        Text(name).font(.headline).lineLimit(2).truncationMode(.middle)
                        Spacer()
                        Button { appearance = FolderAppearance() } label: {
                            Label(String(localized: "folders.reset"), systemImage: "arrow.counterclockwise")
                                .labelStyle(.iconOnly)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .disabled(appearance == FolderAppearance())
                        .accessibilityIdentifier("folders.styleReset")
                    }
                    .padding(.vertical, 8)
                }
                Section(String(localized: "folders.selectColor")) {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(FolderAppearance.Tint.allCases, id: \.self) { tint in
                            tintButton(tint)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(FolderAppearance.Symbol.allCases, id: \.self) { symbol in
                            symbolButton(symbol)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text(String(localized: "folders.selectIcon"))
                } footer: {
                    Text(String(localized: "folders.styleHint"))
                }
            }
            .navigationTitle(String(localized: "folders.customize"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.save")) {
                        save(appearance)
                        dismiss()
                    }
                    .accessibilityIdentifier("folders.styleSave")
                }
            }
        }
        .tint(.vaultAccent)
    }

    private func tintButton(_ tint: FolderAppearance.Tint) -> some View {
        let chosen = appearance.tint == tint
        let color = tint.color(for: module)
        return Button { appearance.tint = tint } label: {
            ZStack {
                Circle().fill(color.gradient).frame(width: 32, height: 32)
                if chosen {
                    Circle().strokeBorder(color, lineWidth: 2.5).frame(width: 42, height: 42)
                    Image(systemName: "checkmark").foregroundStyle(.white).font(.body.bold())
                } else if tint == .automatic {
                    Image(systemName: "arrow.counterclockwise").foregroundStyle(.white).font(.subheadline.bold())
                }
            }
            .frame(width: 46, height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("folders.tint.\(tint.rawValue)")
        .accessibilityLabel(tint.name)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func symbolButton(_ symbol: FolderAppearance.Symbol) -> some View {
        let chosen = appearance.symbol == symbol
        let color = appearance.tint.color(for: module)
        return Button { appearance.symbol = symbol } label: {
            Image(systemName: symbol.icon(for: module))
                .font(.title3)
                .foregroundStyle(chosen ? .white : Color.primary)
                .frame(width: 46, height: 46)
                .background(chosen ? color : Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("folders.symbol.\(symbol.rawValue)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
