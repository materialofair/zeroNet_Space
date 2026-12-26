import Foundation
import SwiftData

enum FolderModule: String, CaseIterable {
    case photo, video, audio, document, note
}

@Model
final class VaultFolder {
    var id: UUID
    var name: String
    var moduleRawValue: String
    var parentID: UUID?

    init(name: String, parentID: UUID?, module: FolderModule) {
        id = UUID()
        self.name = name
        self.parentID = parentID
        moduleRawValue = module.rawValue
    }
}
