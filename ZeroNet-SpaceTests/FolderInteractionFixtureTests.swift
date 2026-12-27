import SwiftData
import UIKit
import XCTest
@testable import ZeroNet_Space

/// A new, disposable simulator only. No access to Photos, camera or microphone.
@MainActor
final class FolderInteractionFixtureTests: XCTestCase {
    func testPrepareFolderLibraries() throws {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        try XCTSkipUnless(device.hasPrefix("SealedPocket-Folders-"))
        let schema = RecoveryFixture.schema
        let vault = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = vault.mainContext
        context.autosaveEnabled = false
        let keychain = KeychainService.shared
        try XCTSkipUnless(!keychain.isPasswordSet(), "Requires a new simulator")
        try XCTSkipUnless(try context.fetchCount(FetchDescriptor<MediaItem>()) == 0)
        try XCTSkipUnless(try context.fetchCount(FetchDescriptor<SecretNote>()) == 0)
        try XCTSkipUnless(try context.fetchCount(FetchDescriptor<VaultFolder>()) == 0)
        let key = try keychain.savePassword(device)
        for module in FolderModule.allCases {
            let travel = VaultFolder(name: "海边旅行", parentID: nil, module: module)
            let home = VaultFolder(name: "家人", parentID: nil, module: module)
            context.insert(travel)
            context.insert(home)
            for parent in [travel.id, home.id] {
                context.insert(VaultFolder(name: "票据", parentID: parent, module: module))
            }
            context.insert(VaultFolder(name: "第一天", parentID: travel.id, module: module))
            for title in ["灵感", "项目 10", "项目 2", "待读", "证件资料"] {
                context.insert(VaultFolder(name: title, parentID: nil, module: module))
            }
        }
        for _ in 0..<2 {
            try ProtectionVaultSample.insert(into: context, key: key) { _ in }
        }
        let photos = try context.fetch(FetchDescriptor<MediaItem>()).filter { $0.type == .photo }
        let travels = try context.fetch(FetchDescriptor<VaultFolder>()).filter { $0.name == "海边旅行" }
        for (index, item) in photos.enumerated() {
            item.folderID = travels.first { $0.moduleRawValue == "photo" }?.id
            item.fileName = "Ferry \(index + 1)"
        }
        for index in 0..<9 {
            let card = illustration(index)
            let path = try FileStorageService.shared.saveEncrypted(data: EncryptionService.shared.encrypt(data: card, password: key))
            context.insert(MediaItem(fileName: "Coast \(index + 1)", fileExtension: ".png",
                                     fileSize: Int64(card.count), type: .photo, encryptedPath: path,
                                     thumbnailData: try VaultThumbnail.seal(card, key: key),
                                     createdAt: Date(timeIntervalSince1970: 1_760_000_000 - Double(index))))
        }
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VaultFolder>()), 50)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MediaItem>()), 19)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SecretNote>()), 2)
    }

    private func illustration(_ index: Int) -> Data {
        let size = CGSize(width: 290, height: 270)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).pngData { renderer in
            let cg = renderer.cgContext
            let hue: CGFloat = [0.51, 0.045, 0.62, 0.43, 0.1, 0.54, 0.06, 0.58, 0.48][index]
            UIColor(hue: hue, saturation: 0.32, brightness: 0.98, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 1, green: 0.94, blue: 0.70, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: 35 + (index * 83) % 140, y: 18 + index * 3, width: 72, height: 72))
            for layer in 0...2 {
                let baseline = CGFloat(114 + 48 * layer)
                UIColor(hue: hue, saturation: 0.48, brightness: 0.78 - 0.17 * CGFloat(layer), alpha: 1).setFill()
                cg.move(to: CGPoint(x: 0, y: size.height))
                for x in stride(from: 0, through: 290, by: 2) {
                    let wave = sin(Double(x) / 64 + Double(index * 2 + layer))
                    cg.addLine(to: CGPoint(x: CGFloat(x), y: baseline + 30 * wave))
                }
                cg.addLine(to: CGPoint(x: size.width, y: size.height))
                cg.fillPath()
            }
        }
    }
}
