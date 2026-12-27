import XCTest
@testable import ZeroNet_Space

/// Checks compiled app resources, rather than relying on source catalog key counts.
final class LocalizationCoverageTests: XCTestCase {
    private let languages = ["en", "zh-Hans", "zh-Hant", "ja", "pl", "de", "fr", "es", "pt-BR", "id"]
    private let keys = ["setup.header.title", "login.unlock", "tab.photos", "tab.media", "tab.audio", "tab.files", "tab.secretSpace", "tab.settings", "action.cancel", "action.confirm", "filePreview.error.decrypt", "iap.restorePurchases", "iap.error.noPurchaseToRestore", "diary.exportFiles", "media.error.deleteFailed",
                        "iap.vipFolders", "folders.root", "folders.up", "folders.addItems", "folders.noItems", "folders.vipRequired",
                        "folders.deleteExplanation", "folders.error.name", "folders.error.duplicate", "folders.error.cycle",
                        "auth.passwordRange", "auth.vaultWarning", "auth.vaultOffline", "vip.folders", "vip.buy", "vip.title",
                        "vip.diary", "vip.imports", "vip.recording", "vip.continueFree", "vip.restoreHint", "vip.benefits", "vip.extras",
                        "export.allLibraries", "export.plainCopies", "import.savedCount", "import.stored", "import.slotsLeft", "import.chosen", "import.over", "import.first", "import.countRetry",
                        "import.retryCount", "import.separate", "import.reselect", "import.sourceNotice", "library.searchAll",
                        "library.moved", "library.noMatches", "importError.originalUnavailable", "importError.passwordOrDamage",
                        "folders.error.item", "folders.error.access", "folders.error.destination",
                        "lookup.title", "lookup.placeholder", "lookup.scope", "lookup.privacy", "lookup.enable", "lookup.vip",
                        "lookup.sample", "lookup.sampleHint", "lookup.samplePhoto", "lookup.samplePDF", "lookup.sampleNote",
                        "lookup.sampleText", "lookup.sampleFolder", "lookup.sampleQuery", "lookup.progress", "lookup.paused",
                        "lookup.pause", "lookup.resume", "lookup.rebuild", "lookup.clear", "lookup.clearHint", "lookup.ready",
                        "lookup.empty", "lookup.skipped", "lookup.noResults", "lookup.noResultsHint", "lookup.page",
                        "lookup.manage", "lookup.error", "lookup.saveError", "lookup.clearError", "lookup.openError",
                        "lookup.loading", "lookup.partial", "lookup.found", "lookup.hint", "lookup.scopePhoto", "lookup.scopePDF",
                        "lookup.scopeDiary"]

    func testPrivacyPolicyMatchesPublicStoreURL() throws {
        let url = try XCTUnwrap(AppConstants.privacyPolicyURL)
        XCTAssertEqual(url.absoluteString, "https://github.com/materialofair/zeroNet_Space/blob/main/PRIVACY_POLICY.md")
    }

    func testNewFeaturesInEveryCompiledLanguage() throws {
        let keys = [
            "folders.newChild", "folders.rename", "folders.all", "folders.unfiled", "folders.useName",
            "folders.pin", "folders.unpin", "folders.pinned",
            "folders.children", "folders.first", "folders.noChildren", "folders.howTo", "folders.search",
            "folders.searchItems", "folders.current", "folders.moveHere", "folders.mixedTypes",
            "folders.allFiled", "folders.emptyHere", "folders.showAll",
            "folders.default", "folders.blue", "folders.teal", "folders.violet", "folders.orange",
            "folders.rose", "folders.green", "folders.customize", "folders.reset", "folders.styleHint",
            "auto.advice", "auto.checked", "auto.choose", "auto.credential", "auto.deferred", "auto.failed",
            "auto.hint", "auto.history", "auto.keep", "auto.none", "auto.now", "auto.provider",
            "auto.received", "auto.start", "auto.stop", "auto.subtitle", "auto.sync", "auto.syncHint",
            "auto.syncStart", "auto.title", "auto.warning", "bio.calculator", "bio.disable", "bio.enable",
            "bio.enabled", "bio.failed", "bio.hint", "bio.reason", "bio.reset", "bio.title", "bio.unlock",
            "camera.denied", "camera.hint", "camera.photo", "camera.title", "camera.unavailable",
            "camera.video", "code.confirm", "code.continue", "code.enter", "code.format", "code.generate",
            "code.mismatch", "code.record", "code.review", "code.separate", "code.title", "code.use",
            "code.warning", "inbox.changed", "inbox.disabled", "inbox.full", "inbox.invalid", "inbox.limit",
            "inbox.title", "inbox.unavailable", "inbox.unsupported", "live.copyWarning", "live.denied",
            "live.incomplete", "live.play", "live.purpose", "live.save", "live.saved", "live.size",
            "live.title", "mask.codes", "mask.detect", "mask.dimensions", "mask.drag", "mask.edit",
            "mask.error", "mask.faces", "mask.format", "mask.location", "mask.metadata", "mask.notice",
            "mask.partial", "mask.preview", "mask.review", "mask.scope", "mask.share", "mask.still",
            "mask.text", "mask.title", "mask.undo", "mask.verify", "originals.batch", "originals.browse",
            "originals.hint", "originals.save", "originals.saved", "originals.title", "originals.warning",
            "packet.build", "packet.contents", "packet.count", "packet.delivery", "packet.excluded",
            "packet.help", "packet.hint", "packet.only", "packet.password", "packet.review", "packet.saved",
            "packet.send", "packet.size", "packet.title", "packet.verified", "pair.mismatch", "pair.prompt",
            "pair.receipt", "pair.title", "privacy.allowed", "privacy.camera", "privacy.denied",
            "privacy.files", "privacy.limited", "privacy.local", "privacy.mic", "privacy.offline",
            "privacy.optional", "privacy.pending", "privacy.permission", "privacy.photos", "privacy.policy", "privacy.system",
            "privacy.temp", "privacy.title", "reader.desktop", "reader.instructions", "reader.missing",
            "reader.save", "reader.saved", "scan.denied", "scan.disable", "scan.enable", "scan.hint",
            "scan.index", "scan.limit", "scan.privacy", "scan.revoke", "scan.title", "scan.unavailable",
            "shield.capture", "shield.captureHint", "shield.flip", "shield.flipHint", "shield.resume",
            "shield.title", "transfer.continue", "transfer.review", "transfer.scope", "transfer.send",
            "tray.discard", "tray.discardHint", "tray.empty", "tray.enabled", "tray.hint", "tray.how",
            "tray.import", "tray.imported", "tray.pause", "tray.pending", "tray.saved", "tray.scope",
            "tray.unreadable", "versions.archive", "versions.compare", "versions.details",
            "versions.filePolicy", "versions.full", "versions.keep", "versions.local", "versions.name",
            "versions.notePolicy", "versions.only", "versions.photos", "versions.received", "versions.saved",
            "versions.unavailable", "visual.animals", "visual.beach", "visual.bird", "visual.blue",
            "visual.building", "visual.car", "visual.cat", "visual.city", "visual.closest", "visual.compare",
            "visual.dark", "visual.disable", "visual.disableHint", "visual.document", "visual.dog",
            "visual.enable", "visual.flowers", "visual.food", "visual.green", "visual.group", "visual.hint",
            "visual.landscape", "visual.light", "visual.limited", "visual.match", "visual.mountain",
            "visual.orange", "visual.people", "visual.pink", "visual.placeholder", "visual.plants",
            "visual.portrait", "visual.privacy", "visual.progress", "visual.purple", "visual.receipt",
            "visual.red", "visual.screen", "visual.skipped", "visual.sky", "visual.snow", "visual.sunset",
            "visual.title", "visual.train", "visual.vehicle", "visual.water", "visual.yellow",
        ]
        for language in languages {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let url = URL(fileURLWithPath: path).appendingPathComponent("Localizable.strings")
            let data = try Data(contentsOf: url)
            let strings = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            for key in keys {
                let value = try XCTUnwrap(strings[key], "\(language) missing \(key)")
                XCTAssertFalse(value.isEmpty || value == key, "\(language) missing \(key)")
                let expected = Bundle.main.localizedString(forKey: key, value: nil, table: "Localizable")
                XCTAssertEqual(value.components(separatedBy: "%").dropFirst().compactMap(\.first),
                               expected.components(separatedBy: "%").dropFirst().compactMap(\.first),
                               "\(language) \(key)")
            }
        }
    }

    func testCompiledProtectionResourcesAndPlaceholders() throws {
        let protectionKeys = [
            "backup.search", "backup.type", "backup.onlyMatches", "backup.clearFilter", "backup.omittedPreviews",
            "backup.restoreFolders", "backup.restoredFolders", "backup.confirmFolders", "protection.selected",
            "backup.build", "backup.changed", "backup.changes", "backup.checking", "backup.choose",
            "backup.confirm", "backup.create", "backup.createHint", "backup.empty",
            "backup.excludes", "backup.fit", "backup.folders", "backup.invalid", "backup.local",
            "backup.mergeHint", "backup.notSaved", "backup.open", "backup.openHint",
            "backup.password", "backup.passwordHelp", "backup.pending", "backup.preflight",
            "backup.quota", "backup.repeat", "backup.restore", "backup.restored",
            "backup.restoring", "backup.save", "backup.saveFailed", "backup.saved",
            "backup.scope", "backup.separate", "backup.shortcut", "backup.size", "backup.skipped",
            "backup.stay", "backup.unreadable", "backup.upToDate", "backup.verified",
            "backup.verify", "backup.verifyCopy", "backup.writing", "check.group",
            "check.help", "check.keepHint", "check.keepOldest", "check.largest",
            "check.move", "check.moved", "check.none", "check.readable",
            "check.run", "check.savings", "check.subtitle", "check.title",
            "check.unreadable", "check.unreadableHint", "protection.error", "protection.library",
            "protection.progress", "protection.summary", "protection.title", "protection.verify",
            "trash.cleanupFailed", "trash.confirm", "trash.empty", "trash.expires",
            "trash.failed", "trash.folderHint", "trash.help", "trash.purge",
            "trash.quota", "trash.restore", "trash.summary", "trash.title",
            "trash.warning"
        ]
        for language in languages {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in protectionKeys {
                let value = bundle.localizedString(forKey: key, value: "", table: "Localizable")
                XCTAssertFalse(value == key || value.isEmpty, "\(language) missing \(key)")
                let tokens = value.components(separatedBy: "%").dropFirst().compactMap(\.first)
                let integers = ["protection.selected", "backup.confirmFolders", "backup.onlyMatches", "backup.omittedPreviews",
                                "backup.changes", "backup.confirm", "backup.quota", "backup.restored", "backup.skipped",
                                "check.group", "trash.confirm", "trash.warning", "trash.quota"]
                let pairs = ["check.readable", "protection.progress"]
                let expected = pairs.contains(key) ? "dd" : integers.contains(key) ? "d" : key == "trash.expires" ? "@" : ""
                XCTAssertEqual(String(tokens), expected, "\(language) \(key)")
            }
        }
    }

    func testCompiledLanguagesAndCriticalFlows() throws {
        for language in languages {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), "Missing bundled locale: \(language)")
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                let text = bundle.localizedString(forKey: key, value: "__MISSING__", table: "Localizable")
                XCTAssertNotEqual(text, "__MISSING__", "\(language): \(key)")
                XCTAssertNotEqual(text, key, "\(language): leaked key \(key)")
                XCTAssertFalse(text.isEmpty, "\(language): empty \(key)")
            }
            let permissionsPath = try XCTUnwrap(bundle.path(forResource: "InfoPlist", ofType: "strings"))
            let data = try Data(contentsOf: URL(fileURLWithPath: permissionsPath))
            let permissions = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            XCTAssertEqual(permissions["CFBundleDisplayName"], "SealedPocket")
            for key in ["NSMicrophoneUsageDescription", "NSPhotoLibraryUsageDescription", "NSFaceIDUsageDescription", "NSCameraUsageDescription", "NSPhotoLibraryAddUsageDescription"] {
                XCTAssertFalse(try XCTUnwrap(permissions[key]).isEmpty)
            }
        }
    }

    func testSearchProgressFormatsAndSampleNumber() throws {
        for language in languages {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in ["lookup.progress", "lookup.paused", "lookup.page", "lookup.found", "lookup.ready", "lookup.skipped"] {
                let format = bundle.localizedString(forKey: key, value: nil, table: "Localizable")
                let count = key == "lookup.progress" || key == "lookup.paused" ? 2 : 1
                XCTAssertEqual(format.components(separatedBy: "%d").count - 1, count, "\(language): \(key)")
                XCTAssertFalse(format.replacingOccurrences(of: "%d", with: "").contains("%"), "\(language): \(key)")
            }
            for key in ["lookup.sampleQuery", "lookup.sampleText"] {
                let text = bundle.localizedString(forKey: key, value: nil, table: "Localizable")
                XCTAssertTrue(text.contains("7316"), "\(language): \(key)")
            }
        }
    }

    func testPolishPluralRendering() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "pl", ofType: "lproj"))
        let bundle = try XCTUnwrap(Bundle(path: path))
        let format = bundle.localizedString(forKey: "folders.itemCount", value: nil, table: "Localizable")
        let expected = [1: "1 element", 2: "2 elementy", 5: "5 elementów", 12: "12 elementów", 22: "22 elementy"]
        for (count, text) in expected {
            XCTAssertEqual(String(format: format, locale: Locale(identifier: "pl_PL"), count), text)
        }
    }

    func testOtherAddedLanguagePluralRendering() throws {
        let samples: [(String, String, String)] = [
            ("en", "1 item", "2 items"),
            ("de", "1 Element", "2 Elemente"),
            ("fr", "1 élément", "2 éléments"),
            ("es", "1 elemento", "2 elementos"),
            ("pt-BR", "1 item", "2 itens"),
            ("id", "1 item", "2 item")
        ]
        for (language, one, other) in samples {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            let format = bundle.localizedString(forKey: "folders.itemCount", value: nil, table: "Localizable")
            XCTAssertEqual(String(format: format, locale: Locale(identifier: language), 1), one)
            XCTAssertEqual(String(format: format, locale: Locale(identifier: language), 2), other)
        }
    }
}
