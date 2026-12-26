import SwiftData
import SwiftUI

/// A second owner check is required even when the current library was already unlocked.
/// The proof is scoped to this presentation. Never retain the password in a navigation route.
@MainActor
struct GuestOwnerSession {
    let auth: AuthenticationViewModel
    let generation: UUID

    var active: Bool {
        GuestModeManager.shared.isOwnerMode && auth.canPresentSensitiveResult(generation)
    }

    func ownerKey() throws -> String {
        guard active, let key = auth.sessionPassword else { throw CancellationError() }
        return key
    }

    func check(_ profile: GuestProfile) throws {
        guard active, try GuestCredentials.shared.profiles().contains(profile) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
    }
}

struct GuestSpacesView: View {
    var body: some View {
        GuestOwnerGate { owner in
            GuestSpaceList(owner: owner)
        }
        .navigationTitle(String(localized: "spaces.title"))
        .navigationBarTitleDisplayMode(.inline)
        .tint(.vaultAccent)
    }
}

struct GuestOwnerGate<Content: View>: View {
    var canCancel = false
    var hint = String(localized: "spaces.verifyHint")
    @ViewBuilder let content: (GuestOwnerSession) -> Content
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthenticationViewModel
    @EnvironmentObject private var guest: GuestModeManager
    @State private var verified: UUID?

    var body: some View {
        Group {
            if guest.isOwnerMode, auth.isAuthenticated {
                if let verified, auth.canPresentSensitiveResult(verified) {
                    content(GuestOwnerSession(auth: auth, generation: verified))
                } else {
                    Form {
                        Section {
                            Label(hint, systemImage: "lock.shield")
                                .foregroundStyle(.secondary)
                                .font(.callout)
                            GuestOwnerCheck(auth: auth) { verified = auth.presentationGeneration }
                        }
                    }
                    .toolbar {
                        if canCancel {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(String(localized: "common.close")) { dismiss() }
                                    .accessibilityIdentifier("spaces.close")
                            }
                        }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in verified = nil }
    }
}

private struct GuestOwnerCheck: View {
    let auth: AuthenticationViewModel
    let completion: () -> Void
    @State private var password = ""
    @State private var error: String?

    var body: some View {
        SecureField(String(localized: "spaces.ownerPassword"), text: $password)
            .textContentType(.password)
            .accessibilityIdentifier("spaces.ownerPassword")
            .onSubmit(verify)
        if let error {
            Text(error).font(.callout).foregroundStyle(.red)
        }
        Button(String(localized: "spaces.verify"), action: verify)
            .disabled(password.isEmpty)
            .accessibilityIdentifier("spaces.verify")
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in password = "" }
    }

    private func verify() {
        guard !password.isEmpty, GuestModeManager.shared.isOwnerMode, auth.isAuthenticated else { return }
        defer { password = "" }
        guard auth.verifyPassword(password) else {
            error = auth.errorMessage ?? String(localized: "settings.changePassword.error.invalidCurrent")
            return
        }
        error = nil
        completion()
    }
}

private struct GuestSpaceList: View {
    let owner: GuestOwnerSession
    @ObservedObject private var settings = AppSettings.shared
    @State private var profiles: [GuestProfile] = []
    @State private var summaries: [UUID: String] = [:]
    @State private var creating = false
    @State private var purchase = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Button {
                    if settings.isVIP { creating = true } else { purchase = true }
                } label: {
                    Label(String(localized: "spaces.new"), systemImage: "person.badge.plus")
                        .font(.headline).padding(.vertical, 5)
                }
                .accessibilityIdentifier("spaces.new")
            } footer: {
                Text(String(localized: "spaces.benefit"))
                Text(String(localized: "spaces.ownerHint"))
            }
            if let error {
                Text(error).foregroundStyle(.secondary)
                Button(String(localized: "common.retry"), action: reload)
            }
            ForEach(profiles) { profile in
                NavigationLink {
                    GuestSpaceDetail(owner: owner, profile: profile)
                } label: {
                    GuestProfileLabel(profile: profile, summary: summaries[profile.id])
                }
                .accessibilityIdentifier("spaces.profile.\(profile.id)")
            }
        }
        .onAppear(perform: reload)
        .sheet(isPresented: $creating, onDismiss: reload) {
            GuestSpaceEditor(owner: owner)
        }
        .sheet(isPresented: $purchase, onDismiss: {
            if settings.isVIP && owner.active { creating = true }
        }) {
            VIPPurchaseView(reason: .guestSpaces) {}
        }
    }

    private func reload() {
        guard owner.active else { return }
        do {
            profiles = try GuestCredentials.shared.profiles()
            summaries.removeAll()
            error = nil
            for profile in profiles {
                if let info = try? GuestTransfer.summary(profile, auth: owner.auth) {
                    summaries[profile.id] = GuestItemSummary.description(assigned: info.assigned, bytes: info.bytes)
                } else {
                    summaries[profile.id] = String(localized: "spaces.unavailable")
                }
            }
        } catch {
            profiles = []
            self.error = String(localized: "spaces.unavailable")
        }
    }
}

struct GuestProfileLabel: View {
    let profile: GuestProfile
    var summary: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: profile.enabled ? "person.fill" : "pause.fill")
                .foregroundStyle(profile.enabled ? Color.vaultAccent : Color.secondary)
                .frame(width: 36, height: 36)
                .background(Color.vaultAccent.opacity(0.09), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name).font(.headline).foregroundStyle(.primary)
                Text([profile.enabled ? String(localized: "spaces.enabled") : String(localized: "spaces.paused"),
                      summary].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }
}

private struct GuestSpaceDetail: View {
    enum Action: String, Identifiable {
        case edit, assign, preview, keep, withdraw, delete
        var id: String { rawValue }
    }

    let owner: GuestOwnerSession
    @State var profile: GuestProfile
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = AppSettings.shared
    @State private var rows: [GuestRow]?
    @State private var action: Action?
    @State private var error: String?
    @State private var removed = false

    var body: some View {
        List {
            Section {
                GuestProfileLabel(profile: profile, summary: rows.map { GuestItemSummary.description($0) })
                if let rows {
                    Button {
                        action = .preview
                    } label: {
                        Label(String(localized: "spaces.preview"), systemImage: "eye")
                    }
                    .accessibilityIdentifier("spaces.preview")
                    LabeledContent(String(localized: "spaces.assigned"), value: "\(rows.filter { $0.sourceID != nil }.count)")
                    LabeledContent(String(localized: "spaces.added"), value: "\(rows.filter { $0.sourceID == nil }.count)")
                } else {
                    Button(String(localized: "common.retry"), action: reload)
                }
            }
            if let rows {
                Section {
                    if settings.isVIP {
                        Button(String(localized: "spaces.assign")) { action = .assign }
                            .accessibilityIdentifier("spaces.assign")
                    }
                    if !rows.isEmpty {
                        Button(String(localized: "spaces.keep")) { action = .keep }
                            .accessibilityIdentifier("spaces.keep")
                    }
                    if rows.contains(where: { $0.sourceID != nil }) {
                        Button(String(localized: "spaces.revoke"), role: .destructive) { action = .withdraw }
                            .accessibilityIdentifier("spaces.withdraw")
                    }
                } footer: {
                    Text(String(localized: "spaces.copyHint"))
                }
            }
            Section {
                Button(String(localized: "spaces.edit")) { action = .edit }
                    .accessibilityIdentifier("spaces.edit")
                Button(profile.enabled ? String(localized: "spaces.pause") : String(localized: "spaces.resume"),
                       action: toggleAccess)
                    .disabled(!settings.isVIP && !profile.enabled)
                    .accessibilityIdentifier("spaces.pause")
            } footer: {
                Text(String(localized: "spaces.pauseHint"))
            }
            Button(String(localized: "spaces.delete"), role: .destructive) { action = .delete }
                .accessibilityIdentifier("spaces.delete")
                .disabled(rows == nil)
        }
        .navigationTitle(profile.name)
        .onAppear(perform: reload)
        .guestSpaceError($error)
        .sheet(item: $action, onDismiss: reload) { choice in
            switch choice {
            case .edit:
                GuestSpaceEditor(owner: owner, existing: profile)
            case .assign:
                NavigationStack { GuestAllocation(owner: owner, profile: profile) }.tint(.vaultAccent)
            case .preview, .keep, .withdraw, .delete:
                if let rows {
                    GuestInventorySheet(owner: owner, profile: profile, action: choice,
                                        rows: choice == .withdraw ? rows.filter { $0.sourceID != nil } : rows) {
                        removed = true
                    }
                }
            }
        }
    }

    private func reload() {
        guard owner.active else { return }
        if removed { dismiss(); return }
        do {
            guard let current = try GuestCredentials.shared.profiles().first(where: { $0.id == profile.id }) else {
                dismiss()
                return
            }
            profile = current
            rows = try GuestTransfer.inventory(current, auth: owner.auth)
        } catch {
            rows = nil
            self.error = String(localized: "spaces.unavailable")
        }
    }

    private func toggleAccess() {
        do {
            try owner.check(profile)
            var changed = profile
            changed.enabled.toggle()
            try GuestCredentials.shared.update(changed, pin: nil, ownerKey: owner.ownerKey())
            profile = changed
        } catch { self.error = error.localizedDescription }
    }
}

private struct GuestInventorySheet: View {
    let owner: GuestOwnerSession
    let profile: GuestProfile
    let action: GuestSpaceDetail.Action
    let rows: [GuestRow]
    let onDeleted: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<UUID>()
    @State private var confirmedOwner = false
    @State private var confirming = false
    @State private var busy = false
    @State private var success = false
    @State private var error: String?

    private var title: String {
        switch action {
        case .delete: String(localized: "spaces.delete")
        case .keep: String(localized: "spaces.keep")
        case .withdraw: String(localized: "spaces.revoke")
        default: String(localized: "spaces.preview")
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    GuestProfileLabel(profile: profile, summary: GuestItemSummary.description(rows))
                    LabeledContent(String(localized: "spaces.all"), value: "\(rows.count)")
                    if action == .delete {
                        Text(String(localized: "spaces.deleteHint")).font(.callout)
                        if !confirmedOwner {
                            GuestOwnerCheck(auth: owner.auth) {
                                guard owner.active else { return }
                                confirmedOwner = true
                                confirming = true
                            }
                        } else {
                            Button(title, role: .destructive) { confirming = true }
                                .accessibilityIdentifier("spaces.retryRemoval")
                        }
                    } else if action == .preview {
                        Label(String(localized: "spaces.readOnly"), systemImage: "eye")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
                GuestItemList(rows: rows, selection: action == .keep || action == .withdraw ? $selection : nil,
                              profile: profile)
            }
            .safeAreaInset(edge: .bottom) {
                if action == .keep || action == .withdraw {
                    Button {
                        if action == .keep { perform(saveFirst: true) } else { confirming = true }
                    } label: {
                        Text("\(title) (\(selection.count))").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(selection.isEmpty)
                    .accessibilityIdentifier("spaces.commit")
                    .padding().background(.bar)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.close")) { dismiss() }.accessibilityIdentifier("spaces.close")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .disabled(busy)
            .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: Capsule()) } }
            .confirmationDialog(action == .delete ? String(localized: "spaces.final") : title,
                                isPresented: $confirming, titleVisibility: .visible) {
                if !rows.isEmpty {
                    Button(action == .delete ? String(localized: "spaces.keepDelete") : String(localized: "spaces.keepRevoke")) {
                        perform(saveFirst: true)
                    }
                }
                Button(title, role: .destructive) { perform(saveFirst: false) }
                    .accessibilityIdentifier("spaces.confirmRemoval")
                Button(String(localized: "common.cancel"), role: .cancel) {}
            } message: {
                Text(action == .delete ? String(localized: "spaces.deleteHint") : String(localized: "spaces.revokeHint"))
            }
            .guestSpaceError($error)
            .alert(String(localized: "spaces.kept"), isPresented: $success) {
                Button(String(localized: "common.done")) { dismiss() }
            }
        }
        .interactiveDismissDisabled(busy)
        .tint(.vaultAccent)
    }

    private func perform(saveFirst: Bool) {
        guard !busy, owner.active, action != .delete || confirmedOwner else { return }
        let ids = action == .delete ? Set(rows.map(\.id)) : selection
        busy = true
        Task {
            var saved = false
            defer { busy = false }
            do {
                try owner.check(profile)
                if action == .delete {
                    let actual = try GuestTransfer.inventory(profile, auth: owner.auth)
                    guard Set(actual.map(\.id)) == ids else { throw CocoaError(.fileReadUnknown) }
                }
                if action == .delete || action == .withdraw {
                    try GuestTransfer.checkRemoval(profile, ids: action == .delete ? nil : ids, auth: owner.auth)
                }
                if saveFirst, !ids.isEmpty {
                    try await GuestTransfer.keep(ids, from: profile, in: context, auth: owner.auth)
                    saved = true
                }
                try owner.check(profile)
                if action == .keep {
                    success = true
                    return
                } else if action == .delete {
                    try await GuestTransfer.delete(profile, auth: owner.auth)
                    onDeleted()
                } else if action == .withdraw {
                    try await GuestTransfer.revoke(ids, from: profile, auth: owner.auth)
                }
                if owner.active { dismiss() }
            } catch {
                if owner.active {
                    self.error = saved ? String(localized: "spaces.savedFirst") : error.localizedDescription
                }
            }
        }
    }
}

extension View {
    func guestSpaceError(_ message: Binding<String?>) -> some View {
        alert(String(localized: "common.error"),
              isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button(String(localized: "common.ok"), role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
