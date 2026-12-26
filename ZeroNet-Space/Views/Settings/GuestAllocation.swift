import SwiftData
import SwiftUI

/// Shortcut from the owner's library. Resolve the supplied IDs again under the verified session.
struct GuestAssignSheet: View {
    let ids: Set<UUID>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GuestOwnerGate(canCancel: true) { owner in
                GuestAllocation(owner: owner, fixedIDs: ids)
            }
            .navigationTitle(String(localized: "spaces.assign"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(.vaultAccent)
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in dismiss() }
    }
}

struct GuestSpaceEditor: View {
    let owner: GuestOwnerSession
    var existing: GuestProfile?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = AppSettings.shared
    @State private var profile = GuestProfile(id: UUID(), name: "", enabled: true, allowImport: true, allowShare: true)
    @State private var pin = ""
    @State private var confirmation = ""
    @State private var choosing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            if choosing {
                GuestAllocation(owner: owner, profile: profile, create: { pending in
                    try GuestCredentials.shared.create(pending, pin: pin, ownerKey: owner.ownerKey())
                    pin = ""
                    confirmation = ""
                }, edit: { choosing = false })
            } else {
                form
            }
        }
        .tint(.vaultAccent)
        .onAppear { if let existing { profile = existing } }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            pin = ""
            confirmation = ""
            dismiss()
        }
    }

    private var form: some View {
        Form {
            Section {
                TextField(String(localized: "spaces.name"), text: $profile.name)
                    .autocorrectionDisabled().modifier(VaultPrivateInput()).privacySensitive()
                    .accessibilityIdentifier("spaces.name")
            } footer: {
                Text(String(localized: "spaces.nameHint"))
            }
            Section {
                SecureField(String(localized: "guestMode.password.placeholder"), text: $pin)
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("spaces.pin")
                SecureField(String(localized: "guestMode.password.confirm"), text: $confirmation)
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("spaces.confirmPin")
            } header: {
                Text(String(localized: "guestMode.password.label"))
            } footer: {
                Text(existing == nil ? String(localized: "spaces.pinHint") : String(localized: "spaces.resetHint"))
            }
            Section {
                Toggle(String(localized: "spaces.import"), isOn: $profile.allowImport)
                    .disabled(!settings.isVIP && existing?.allowImport != true)
                    .accessibilityIdentifier("spaces.import")
                Toggle(String(localized: "spaces.share"), isOn: $profile.allowShare)
                    .disabled(!settings.isVIP && existing?.allowShare != true)
                    .accessibilityIdentifier("spaces.share")
            } header: {
                Text(String(localized: "spaces.permissions"))
            } footer: {
                Text(String(localized: "spaces.deviceHint"))
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(existing == nil ? String(localized: "spaces.new") : String(localized: "spaces.edit"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "common.cancel")) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(existing == nil ? String(localized: "common.continue") : String(localized: "common.save"),
                       action: submit)
                    .disabled(profile.name.isEmpty || (existing == nil && (pin.isEmpty || confirmation.isEmpty)))
                    .accessibilityIdentifier(existing == nil ? "spaces.next" : "spaces.commit")
            }
        }
        .guestSpaceError($error)
    }

    private func submit() {
        guard owner.active else { return }
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(profile.name.count) else {
            error = String(localized: "guestSpace.error.invalidName")
            return
        }
        if existing == nil || !pin.isEmpty || !confirmation.isEmpty {
            guard pin == confirmation else { error = String(localized: "guestMode.error.mismatch"); return }
            do {
                // Check for a collision now so a PIN correction won't discard an item selection.
                try GuestCredentials.shared.validateAvailablePIN(pin, ownerKey: owner.ownerKey())
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
        if let existing {
            do {
                try owner.check(existing)
                try GuestCredentials.shared.update(profile, pin: pin.isEmpty ? nil : pin, ownerKey: owner.ownerKey())
                pin = ""
                confirmation = ""
                dismiss()
            } catch { self.error = error.localizedDescription }
        } else {
            choosing = true
        }
    }
}

/// The owner can either choose items for one guest, or choose guests for an existing selection.
/// Always show the concrete file list and extra storage before writing credentials or copies.
struct GuestAllocation: View {
    let owner: GuestOwnerSession
    var profile: GuestProfile?
    var fixedIDs: Set<UUID>?
    var create: ((GuestProfile) throws -> Void)?
    var edit: (() -> Void)?
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = AppSettings.shared
    @State private var items: [GuestRow] = []
    @State private var guests: [GuestProfile] = []
    @State private var targets = Set<UUID>()
    @State private var selection = Set<UUID>()
    @State private var copies = [UUID: Set<UUID>]()
    @State private var loaded = false
    @State private var reviewing = false
    @State private var busy = false
    @State private var error: String?
    @State private var failedCopy = false
    @State private var finished = false

    private var recipients: [GuestProfile] { guests.filter { targets.contains($0.id) } }
    private var chosen: [GuestRow] { items.filter { selection.contains($0.id) } }
    private var totalItems: Int { copies.values.reduce(0) { $0 + $1.count } }
    private var title: String {
        if reviewing { return String(localized: "spaces.review") }
        return profile == nil ? String(localized: "spaces.assign") : String(localized: "spaces.choose")
    }

    var body: some View {
        List {
            if !loaded {
                Button(String(localized: "common.retry"), action: load)
            } else if reviewing {
                review
            } else if profile != nil {
                GuestItemList(rows: items, selection: $selection)
            } else {
                chooseGuests
            }
        }
        .safeAreaInset(edge: .bottom) {
            if loaded, !guests.isEmpty { footer }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if reviewing || edit != nil {
                    Button {
                        if reviewing { reviewing = false } else { edit?() }
                    } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .accessibilityLabel(String(localized: "common.edit"))
                    .accessibilityIdentifier("spaces.back")
                    .disabled(busy)
                } else {
                    Button(String(localized: "common.cancel")) { dismiss() }
                        .accessibilityIdentifier("spaces.close")
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .disabled(busy)
        .task { if !loaded { load() } }
        .onChange(of: settings.isVIP) { _, enabled in
            if !enabled { dismiss() }
        }
        .guestSpaceError($error)
        .alert(String(localized: "spaces.failedCopy"), isPresented: $failedCopy) {
            Button(String(localized: "common.ok")) { dismiss() }
        }
        .alert(String(localized: "spaces.receipt"), isPresented: $finished) {
            Button(String(localized: "common.done")) { dismiss() }.accessibilityIdentifier("spaces.done")
        }
    }

    @ViewBuilder private var chooseGuests: some View {
        if guests.isEmpty {
            ContentUnavailableView(String(localized: "spaces.addLater"), systemImage: "person.badge.plus")
        } else {
            Section(String(localized: "spaces.targets")) {
                ForEach(guests) { guest in
                    Button {
                        if !targets.insert(guest.id).inserted { targets.remove(guest.id) }
                    } label: {
                        HStack {
                            GuestProfileLabel(profile: guest)
                            Spacer()
                            Image(systemName: targets.contains(guest.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(Color.vaultAccent)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("spaces.target.\(guest.id)")
                    .accessibilityAddTraits(targets.contains(guest.id) ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder private var review: some View {
        Section {
            ForEach(recipients) { guest in
                let pending = copies[guest.id] ?? []
                if !pending.isEmpty && pending.count < selection.count {
                    DisclosureGroup {
                        ForEach(items.filter { pending.contains($0.id) }) { item in
                            Text(item.name)
                        }
                    } label: {
                        LabeledContent(guest.name, value: "\(pending.count)")
                    }
                } else {
                    LabeledContent(guest.name, value: "\(pending.count)")
                }
            }
            LabeledContent(String(localized: "spaces.storage"), value: GuestItemSummary.size(
                copies.values.flatMap { ids in items.filter { ids.contains($0.id) } }
            ))
        } header: {
            Text(String(localized: "spaces.targets"))
        } footer: {
            if selection.isEmpty {
                Text(String(localized: "spaces.emptyNew"))
            } else if totalItems == 0 {
                Text(String(localized: "spaces.noNew"))
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "spaces.copyHint"))
                    if totalItems < selection.count * recipients.count {
                        Text(String(localized: "spaces.already"))
                    }
                }
            }
        }
        if !selection.isEmpty {
            GuestItemList(rows: chosen, selection: nil)
        }
        if let profile, create != nil {
            Section {
                Label(String(localized: "spaces.import"), systemImage: profile.allowImport ? "checkmark.circle.fill" : "minus.circle")
                Label(String(localized: "spaces.share"), systemImage: profile.allowShare ? "checkmark.circle.fill" : "minus.circle")
            } footer: {
                Text(String(localized: "spaces.deviceHint"))
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 6) {
            if busy {
                ProgressView(String(localized: "common.processing"))
            } else if reviewing {
                Button {
                    commit()
                } label: {
                    Text(create == nil ? String(localized: "spaces.distribute") : String(localized: "common.create"))
                        .frame(maxWidth: .infinity)
                }
                .disabled(totalItems == 0 && create == nil)
                .accessibilityIdentifier("spaces.commit")
            } else {
                Text("\(String(localized: "spaces.selected")) \(selection.count) · \(GuestItemSummary.size(chosen))")
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    prepare()
                } label: {
                    Text(String(localized: "spaces.review")).frame(maxWidth: .infinity)
                }
                .disabled(targets.isEmpty || (selection.isEmpty && create == nil))
                .accessibilityIdentifier("spaces.review")
            }
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .frame(maxWidth: .infinity)
        .padding().background(.bar)
    }

    private func load() {
        guard owner.active, settings.isVIP else { dismiss(); return }
        do {
            guests = try profile.map { [$0] } ?? GuestCredentials.shared.profiles()
            if let profile { targets = [profile.id] }
            let inventory = try GuestTransfer.inventory(in: context, auth: owner.auth)
            if let fixedIDs {
                items = inventory.filter { fixedIDs.contains($0.id) }
                guard items.count == fixedIDs.count else { throw CocoaError(.fileReadNoSuchFile) }
                selection = fixedIDs
            } else {
                items = inventory
            }
            loaded = true
        } catch { self.error = String(localized: "spaces.unavailable") }
    }

    private func prepare() {
        guard owner.active, !recipients.isEmpty else { return }
        do {
            copies.removeAll()
            for guest in recipients {
                var pending = selection
                if create == nil {
                    try owner.check(guest)
                    let current = try GuestTransfer.inventory(guest, auth: owner.auth)
                    pending.subtract(current.compactMap(\.sourceID))
                }
                copies[guest.id] = pending
            }
            reviewing = true
        } catch { self.error = String(localized: "spaces.unavailable") }
    }

    private func commit() {
        guard owner.active, settings.isVIP, !busy, !recipients.isEmpty else { return }
        busy = true
        Task {
            var created = false
            var completed: [String] = []
            defer { busy = false }
            do {
                for guest in recipients {
                    guard owner.active, settings.isVIP else { throw CancellationError() }
                    var destination = guest
                    if let create {
                        // Interruptions must not enable sign-in before the selected copies are committed.
                        destination.enabled = false
                        try create(destination)
                        created = true
                    }
                    try owner.check(destination)
                    if let pending = copies[guest.id], !pending.isEmpty {
                        try await GuestTransfer.assign(pending, to: destination, in: context, auth: owner.auth)
                        completed.append(guest.name)
                    }
                    if created {
                        try owner.check(destination)
                        try GuestCredentials.shared.update(guest, pin: nil, ownerKey: owner.ownerKey())
                    }
                }
                if owner.active {
                    if create != nil { dismiss() }
                    else { finished = true }
                }
            } catch {
                guard owner.active else { return }
                if created {
                    failedCopy = true
                } else if !completed.isEmpty {
                    self.error = [String(localized: "spaces.receipt"), completed.joined(separator: ", "),
                                  error.localizedDescription].joined(separator: "\n")
                    reviewing = false
                } else {
                    self.error = error.localizedDescription
                    if create != nil { reviewing = false }
                }
            }
        }
    }
}
