import Foundation

/// A difference in record metadata is a reason to review the two versions.
/// Never infer which one the owner prefers from timestamps or file size.
nonisolated struct BackupVersions: Sendable {
    struct Excerpt: Sendable {
        let title: String
        let text: String
        let photos: Int

        init(_ document: DiaryDocument) {
            title = String(document.title.prefix(256))
            photos = document.photoCount
            var excerpt = ""
            var left = 600
            for run in document.runs where !run.text.isEmpty {
                let piece = run.text.prefix(left + 1)
                if piece.count > left {
                    excerpt += piece.prefix(left) + "…"
                    break
                }
                excerpt += piece
                left -= piece.count
            }
            text = excerpt
        }
    }

    let local: Excerpt
    let archived: Excerpt

    static func copyName(_ name: String, ext: String = "") -> String {
        // Preserve the original name when prefixing it would make the copy
        // unrepresentable in a subsequent backup.
        let result = String(format: String(localized: "versions.name"), name)
        return result.utf8.count + ext.utf8.count <= 4_096 ? result : name
    }
}

extension OwnerLibrary {
    func compareDiary(_ local: VaultEntry, with url: URL, password: String, preview: VerifiedBackup)
        async throws -> BackupVersions {
        let key = try key()
        guard local.isDiary, try availability(for: preview).versions[local.id] == local else {
            throw BackupProblem.changed
        }
        let (checked, excerpt) = try await inspectBackup(url, password: password, excerptID: local.id)
        guard let excerpt, checked.fingerprint == preview.fingerprint else { throw BackupProblem.changed }
        let source = try diarySource(local.id)
        let storage = resources.diary
        let current = try await vaultWork {
            try BackupVersions.Excerpt(source.read(using: storage, key: key))
        }
        guard try availability(for: preview).versions[local.id] == local else { throw BackupProblem.changed }
        return BackupVersions(local: current, archived: excerpt)
    }
}
