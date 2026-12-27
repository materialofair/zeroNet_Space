import Foundation
import SwiftData

/// The allowance is shared across all media libraries, regardless of folder.
struct ImportQuota {
    struct LimitReached: LocalizedError {
        let remaining: Int

        var errorDescription: String? {
            String(format: String(localized: "import.slotsLeft"), remaining)
        }
    }

    // Deleted material still occupies space. Restoring it never needs a purchase
    // or a second slot. Permanent removal releases the reserved slot.
    let inTrash: Int
    let used: Int
    var remaining: Int { max(0, AppConstants.freeImportLimit - used) }

    @MainActor
    init(in context: ModelContext) throws {
        if context.container.schema.entities.contains(where: { $0.name == "VaultTrashItem" }) {
            inTrash = try context.fetchCount(FetchDescriptor<VaultTrashItem>(predicate: #Predicate {
                $0.encryptedPath != nil
            }))
        } else { inTrash = 0 }
        used = try context.fetchCount(FetchDescriptor<MediaItem>()) + inTrash
    }

    @MainActor
    static func check(additional: Int, in context: ModelContext) throws {
        guard !AppSettings.shared.isVIP else { return }
        let quota = try ImportQuota(in: context)
        if additional > quota.remaining {
            throw LimitReached(remaining: quota.remaining)
        }
    }
}
