import SwiftUI

struct BackupCodeButton: View {
    let generating: Bool
    let use: (String) -> Void
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Label(generating ? String(localized: "code.generate") : String(localized: "code.enter"),
                  systemImage: generating ? "key.horizontal" : "number.square")
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier(generating ? "code.generate" : "code.enter")
        .sheet(isPresented: $showing) {
            BackupCodeView(generating: generating, use: use)
        }
    }
}

private struct BackupCodeView: View {
    let generating: Bool
    let use: (String) -> Void
    @EnvironmentObject private var authentication: AuthenticationViewModel
    @EnvironmentObject private var guest: GuestModeManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isSceneCaptured) private var captured
    @Environment(\.scenePhase) private var phase
    @State private var code: BackupCode?
    @State private var generation: UUID?
    @State private var entry = ""
    @State private var checking = false
    @FocusState private var focused: Bool
    @ScaledMetric(relativeTo: .title3) private var groupWidth: CGFloat = 130

    private var active: Bool {
        guard let generation else { return false }
        return guest.isOwnerMode && authentication.canPresentSensitiveResult(generation)
    }

    var body: some View {
        NavigationStack {
            Group {
                if captured {
                    ContentUnavailableView(String(localized: "shield.resume"), systemImage: "eye.slash")
                } else if phase == .active && active {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if let code, !checking {
                                writeDown(code)
                            } else {
                                confirm
                            }
                        }
                        .frame(maxWidth: 540, alignment: .leading)
                        .padding(20)
                        .frame(maxWidth: .infinity)
                    }
                    .privacySensitive()
                    .scrollDismissesKeyboard(.interactively)
                } else {
                    Color(uiColor: .systemBackground)
                }
            }
            .navigationTitle(String(localized: "code.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel"), action: close)
                        .accessibilityIdentifier("code.cancel")
                }
            }
        }
        .onAppear {
            guard generation == nil else { return }
            generation = authentication.presentationGeneration
            guard active else { close(); return }
            if generating { code = BackupCode() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in close() }
        .onChange(of: phase) { _, value in if value == .background { close() } }
        .onDisappear(perform: clear)
    }

    @ViewBuilder private func writeDown(_ value: BackupCode) -> some View {
        Text(String(localized: "code.record")).font(.title2.bold())
        Text(String(localized: "code.separate")).foregroundStyle(.secondary)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: min(265, groupWidth)), spacing: 10)], spacing: 10) {
            ForEach(Array(value.groups.enumerated()), id: \.offset) { index, group in
                HStack(spacing: 8) {
                    Text(String(index + 1))
                        .font(.caption2.bold()).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(group)
                        .font(.system(.title3, design: .monospaced, weight: .semibold))
                        .minimumScaleFactor(0.7).lineLimit(1)
                        .accessibilityLabel(group.map(String.init).joined(separator: " "))
                        .accessibilityIdentifier("code.group.\(index)")
                }
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        Label(String(localized: "code.warning"), systemImage: "exclamationmark.shield")
            .font(.callout)
        Button {
            checking = true
        } label: {
            Text(String(localized: "code.continue")).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("code.next")
    }

    @ViewBuilder private var confirm: some View {
        let parsed = BackupCode(entry: entry)
        let valid = generating ? code?.accepts(entry) == true : parsed != nil
        Text(generating ? String(localized: "code.confirm") : String(localized: "code.enter"))
            .font(.title2.bold())
        Text(String(localized: "code.format")).foregroundStyle(.secondary)
        SecureField(String(localized: "code.title"), text: $entry)
            .textFieldStyle(.roundedBorder).keyboardType(.numberPad)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .focused($focused)
            .accessibilityIdentifier("code.input")
            .onAppear { focused = true }
            .onChange(of: entry) { _, text in
                if text.utf8.count > 96 { entry = "" }
            }
        let count = entry.utf8.filter { (48...57).contains($0) }.count
        HStack {
            ProgressView(value: Double(min(count, BackupCode.length)), total: Double(BackupCode.length))
            Text(verbatim: "\(count) / \(BackupCode.length)").monospacedDigit()
        }
        if !valid && (count >= BackupCode.length || entry.contains { !($0.isASCII && $0.isNumber) && !$0.isWhitespace && $0 != "-" }) {
            Text(String(localized: "code.mismatch"))
                .foregroundStyle(.red)
                .accessibilityIdentifier("code.mismatch")
        }
        Button {
            guard valid, let parsed, active, phase == .active, !captured else { return }
            use(parsed.digits)
            close()
        } label: {
            Text(String(localized: "code.use")).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!valid)
        .accessibilityIdentifier("code.use")
        if generating {
            Button(String(localized: "code.review")) {
                focused = false
                entry = ""
                checking = false
            }
            .accessibilityIdentifier("code.review")
        }
    }

    private func clear() {
        focused = false
        generation = nil
        entry = ""
        code = nil
    }

    private func close() {
        clear()
        dismiss()
    }
}
