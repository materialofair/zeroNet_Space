//
//  EncryptionService.swift
//  ZeroNet-Space
//
//  文件加密/解密服务
//  使用AES-256-GCM加密算法
//

import CommonCrypto
import CryptoKit
import Foundation

/// 加密错误类型
enum EncryptionError: Error {
    case invalidPassword  // 无效密码
    case encryptionFailed(underlying: Error?)  // 加密失败（包含底层错误）
    case decryptionFailed(underlying: Error?)  // 解密失败（包含底层错误）
    case invalidData  // 无效数据
    case keyDerivationFailed  // 密钥派生失败
    case dataCorrupted  // 数据损坏或被篡改
    case fileTooLarge(size: Int64, limit: Int64)  // 文件过大
    case fileNotFound(path: String)  // 文件不存在
    case fileAccessDenied(path: String)  // 文件访问权限不足
    case insufficientStorage  // 存储空间不足
    case ioError(underlying: Error)  // IO错误

    var localizedDescription: String {
        switch self {
        case .invalidPassword:
            return String(localized: "encryptionError.invalidPassword")
        case .encryptionFailed(let error):
            if let error = error {
                return String(
                    format: String(localized: "encryptionError.encryptFailedWithReason"),
                    error.localizedDescription)
            }
            return String(localized: "encryptionError.encryptFailed")
        case .decryptionFailed(let error):
            if let error = error {
                return String(
                    format: String(localized: "encryptionError.decryptFailedWithReason"),
                    error.localizedDescription)
            }
            return String(localized: "encryptionError.decryptFailed")
        case .invalidData:
            return String(localized: "encryptionError.invalidData")
        case .keyDerivationFailed:
            return String(localized: "encryptionError.keyDerivationFailed")
        case .dataCorrupted:
            return String(localized: "encryptionError.dataCorrupted")
        case .fileTooLarge(let size, let limit):
            let sizeMB = Double(size) / (1024 * 1024)
            let limitMB = Double(limit) / (1024 * 1024)
            return String(
                format: String(localized: "encryptionError.fileTooLargeDetail"),
                sizeMB,
                limitMB)
        case .fileNotFound(let path):
            return String(
                format: String(localized: "encryptionError.fileNotFound"),
                path)
        case .fileAccessDenied(let path):
            return String(
                format: String(localized: "encryptionError.accessDenied"),
                path)
        case .insufficientStorage:
            return String(localized: "encryptionError.storageInsufficient")
        case .ioError(let error):
            return String(
                format: String(localized: "encryptionError.ioError"),
                error.localizedDescription)
        }
    }
}

/// 加密服务
/// 提供AES-256-GCM加密和解密功能
nonisolated class EncryptionService: @unchecked Sendable {

    // MARK: - Singleton

    static let shared = EncryptionService()
    private init() {}

    // MARK: - Constants

    private let saltLength = AppConstants.saltLength  // 16字节
    private let ivLength = AppConstants.ivLength  // 12字节（GCM推荐）
    private let tagLength = AppConstants.tagLength  // 16字节
    private let iterations = AppConstants.pbkdf2Iterations  // 10万次
    private let chunkMagic = "ZNSC".data(using: .utf8)!
    private let chunkVersion: UInt8 = 1
    private let chunkSize = 4 * 1024 * 1024  // 4MB
    private let maxFileSize: Int64 = 500 * 1024 * 1024  // 500MB（单个文件限制）
    private let minFreeSpace: Int64 = 100 * 1024 * 1024  // 100MB（最小可用空间）

    // MARK: - Public Methods

    /// 加密数据
    /// - Parameters:
    ///   - data: 原始数据
    ///   - password: 用户密码
    /// - Returns: 加密后的数据（格式：盐值 + IV + 标签 + 密文）
    /// - Throws: EncryptionError
    func encrypt(data: Data, password: String) throws -> Data {
        guard !password.isEmpty else {
            throw EncryptionError.invalidPassword
        }

        // 1. 生成随机盐值
        let salt = generateSalt()

        // 2. 从密码派生加密密钥
        let key = try deriveKey(from: password, salt: salt)

        // 3. 生成随机IV（初始化向量）
        let iv = generateIV()

        // 4. 使用AES-GCM加密
        do {
            let sealedBox = try AES.GCM.seal(
                data,
                using: key,
                nonce: AES.GCM.Nonce(data: iv)
            )

            guard let ciphertext = sealedBox.ciphertext.withUnsafeBytes({ Data($0) }) as Data?,
                let tag = sealedBox.tag.withUnsafeBytes({ Data($0) }) as Data?
            else {
                throw EncryptionError.encryptionFailed(underlying: nil)
            }

            // 5. 组合：盐值(16) + IV(12) + 标签(16) + 密文(N)
            var encryptedData = Data()
            encryptedData.append(salt)
            encryptedData.append(iv)
            encryptedData.append(tag)
            encryptedData.append(ciphertext)

            print("🔐 数据加密成功：\(data.count) bytes → \(encryptedData.count) bytes")
            return encryptedData

        } catch {
            print("❌ 加密失败: \(error.localizedDescription)")
            throw EncryptionError.encryptionFailed(underlying: error)
        }
    }

    /// 解密数据
    /// - Parameters:
    ///   - encryptedData: 加密的数据
    ///   - password: 用户密码
    /// - Returns: 解密后的原始数据
    /// - Throws: EncryptionError
    func decrypt(encryptedData: Data, password: String) throws -> Data {
        guard !password.isEmpty else {
            throw EncryptionError.invalidPassword
        }

        // 验证数据长度
        let minLength = saltLength + ivLength + tagLength
        guard encryptedData.count > minLength else {
            throw EncryptionError.invalidData
        }

        // 1. 解析加密数据：盐值 + IV + 标签 + 密文
        let salt = encryptedData.subdata(in: 0..<saltLength)
        let iv = encryptedData.subdata(in: saltLength..<(saltLength + ivLength))
        let tag = encryptedData.subdata(
            in: (saltLength + ivLength)..<(saltLength + ivLength + tagLength))
        let ciphertext = encryptedData.subdata(
            in: (saltLength + ivLength + tagLength)..<encryptedData.count)

        // 2. 从密码派生密钥（使用相同的盐值）
        let key = try deriveKey(from: password, salt: salt)

        // 3. 使用AES-GCM解密
        do {
            let sealedBox = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: iv),
                ciphertext: ciphertext,
                tag: tag
            )

            let decryptedData = try AES.GCM.open(sealedBox, using: key)

            print("🔓 数据解密成功：\(encryptedData.count) bytes → \(decryptedData.count) bytes")
            return decryptedData

        } catch CryptoKitError.authenticationFailure {
            // 认证失败 - 密码错误或数据被篡改
            print("❌ 解密失败：认证失败（密码错误或数据被篡改）")
            throw EncryptionError.dataCorrupted
        } catch {
            print("❌ 解密失败: \(error.localizedDescription)")
            throw EncryptionError.decryptionFailed(underlying: error)
        }
    }

    // MARK: - Convenience Methods

    /// 加密文件
    /// - Parameters:
    ///   - fileURL: 文件URL
    ///   - password: 密码
    /// - Returns: 加密后的数据
    /// - Throws: EncryptionError
    func encryptFile(at fileURL: URL, password: String) throws -> Data {
        // 1. 检查文件是否存在
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw EncryptionError.fileNotFound(path: fileURL.path)
        }

        // 2. 检查文件是否可读
        guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
            throw EncryptionError.fileAccessDenied(path: fileURL.path)
        }

        // 3. 检查文件大小
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            let fileSize = attributes[.size] as? Int64 ?? 0

            if fileSize > maxFileSize {
                throw EncryptionError.fileTooLarge(size: fileSize, limit: maxFileSize)
            }

            // 4. 检查存储空间（加密后大小会稍大）
            let requiredSpace = Int64(Double(fileSize) * 1.1) + minFreeSpace
            if let freeSpace = try? getFreeSpace(), freeSpace < requiredSpace {
                throw EncryptionError.insufficientStorage
            }
        } catch let error as EncryptionError {
            throw error
        } catch {
            throw EncryptionError.ioError(underlying: error)
        }

        // 5. 读取并加密
        do {
            let data = try Data(contentsOf: fileURL)
            return try encrypt(data: data, password: password)
        } catch let error as EncryptionError {
            throw error
        } catch {
            throw EncryptionError.ioError(underlying: error)
        }
    }

    /// 解密并保存到文件
    /// - Parameters:
    ///   - encryptedData: 加密数据
    ///   - fileURL: 目标文件URL
    ///   - password: 密码
    /// - Throws: EncryptionError
    func decryptAndSave(encryptedData: Data, to fileURL: URL, password: String) throws {
        // 1. 解密数据
        let decryptedData = try decrypt(encryptedData: encryptedData, password: password)

        // 2. 检查存储空间
        let requiredSpace = Int64(decryptedData.count) + minFreeSpace
        if let freeSpace = try? getFreeSpace(), freeSpace < requiredSpace {
            throw EncryptionError.insufficientStorage
        }

        // 3. 检查目标目录是否可写
        let parentDir = fileURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw EncryptionError.fileAccessDenied(path: parentDir.path)
        }

        // 4. 写入文件
        do {
            try decryptedData.write(to: fileURL, options: .atomic)
        } catch {
            throw EncryptionError.ioError(underlying: error)
        }
    }

    /// 流式加密文件，避免一次性占用大量内存
    func encryptFile(
        inputURL: URL,
        to outputURL: URL,
        password: String,
        preferredChunkSize: Int? = nil,
        expectedBytes: Int? = nil
    ) throws {
        guard !password.isEmpty else {
            throw EncryptionError.invalidPassword
        }

        try Task.checkCancellation()
        let chunkSize = min(64 * 1024 * 1024, max(256 * 1024, preferredChunkSize ?? self.chunkSize))
        let reader = try FileHandle(forReadingFrom: inputURL)
        defer { try? reader.close() }
        let expectedSize = try reader.seekToEnd()
        try reader.seek(toOffset: 0)
        guard expectedSize > 0 else { throw EncryptionError.invalidData }
        if let expectedBytes, expectedBytes != expectedSize { throw EncryptionError.invalidData }
        try writeChunks(to: outputURL, password: password, size: Int64(expectedSize), chunkSize: chunkSize) { emit in
            while let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty {
                try emit(chunk)
            }
        }
    }

    /// Transcode both vault formats directly into a new envelope. Never stage a cleartext original.
    func copyEncrypted(_ input: URL, to output: URL, from source: String, using destination: String,
                       size: Int64) throws {
        guard !source.isEmpty, !destination.isEmpty, size > 0 else { throw EncryptionError.invalidData }
        try writeChunks(to: output, password: destination, size: size, chunkSize: chunkSize) { emit in
            try decryptBlocks(input, password: source, limit: Int(size), isCancelled: { Task.isCancelled }) { data in
                var start = data.startIndex
                while start < data.endIndex {
                    let end = min(start + chunkSize, data.endIndex)
                    try emit(data[start..<end])
                    start = end
                }
            }
        }
    }

    /// Import already authenticated chunks without creating a plaintext file.
    func storeOriginal(to output: URL, password: String, size: Int64,
                       produce: ((_ emit: (Data) throws -> Void) throws -> Void)) throws {
        guard !password.isEmpty, size > 0 else { throw EncryptionError.invalidData }
        try writeChunks(to: output, password: password, size: size, chunkSize: chunkSize, produce: produce)
    }

    private func writeChunks(to output: URL, password: String, size: Int64, chunkSize: Int,
                             produce: ((_ emit: (Data) throws -> Void) throws -> Void)) throws {
        let salt = generateSalt()
        let key = try deriveKey(from: password, salt: salt)
        try writeProtectedFile(to: output) { writer in
            var header = chunkMagic
            header.append(chunkVersion)
            header.append(0)
            header.append(UInt16(clamping: chunkSize / 1024).bigEndianData)
            header.append(salt)
            try writer.write(contentsOf: header)
            var total: Int64 = 0
            try produce { chunk in
                try Task.checkCancellation()
                guard !chunk.isEmpty, chunk.count <= chunkSize, Int64(chunk.count) <= size - total
                else { throw EncryptionError.invalidData }
                total += Int64(chunk.count)
                try autoreleasepool {
                    let iv = generateIV()
                    let sealed = try AES.GCM.seal(chunk, using: key, nonce: AES.GCM.Nonce(data: iv))
                    try writer.write(contentsOf: UInt32(sealed.ciphertext.count).bigEndianData)
                    try writer.write(contentsOf: iv)
                    try writer.write(contentsOf: sealed.tag)
                    try writer.write(contentsOf: sealed.ciphertext)
                }
            }
            guard total == size else { throw EncryptionError.invalidData }
            try writer.write(contentsOf: UInt32(0).bigEndianData)
        }
    }

    /// 流式解密文件
    func decryptFile(
        inputURL: URL,
        to outputURL: URL,
        password: String,
        isCancelled: () -> Bool = { false }
    ) throws {
        try writeProtectedFile(to: outputURL) { writer in
            try decryptBlocks(inputURL, password: password, limit: Int.max - 44, isCancelled: isCancelled) {
                try writer.write(contentsOf: $0)
            }
        }
    }

    /// Indexing never creates a plaintext PDF or image in the filesystem.
    func readForSearch(_ url: URL, password: String, limit: Int) throws -> Data {
        guard limit > 0, limit <= maxFileSize else { throw EncryptionError.invalidData }
        var bytes = Data()
        try decryptBlocks(url, password: password, limit: limit, isCancelled: { Task.isCancelled }) {
            bytes.append($0)
        }
        return bytes
    }

    /// Bounded, authenticated reads for local verification, backups and duplicate checks.
    /// Enforce the original byte count even for a valid shorter stream.
    func readOriginal(_ url: URL, password: String, size: Int64, consume: (Data) throws -> Void) throws {
        guard size > 0, size <= Int64(Int.max - 44),
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw EncryptionError.invalidData }
        var total: Int64 = 0
        try decryptBlocks(url, password: password, limit: Int(size), isCancelled: { Task.isCancelled }) { data in
            total += Int64(data.count)
            try consume(data)
        }
        guard total == size else { throw EncryptionError.invalidData }
    }

    private func decryptBlocks(_ inputURL: URL, password: String, limit: Int,
                               isCancelled: () -> Bool, consume: (Data) throws -> Void) throws {
        guard !password.isEmpty else { throw EncryptionError.invalidPassword }
        let reader = try FileHandle(forReadingFrom: inputURL)
        defer { try? reader.close() }

        func readExactly(_ count: Int) throws -> Data {
            guard let data = try reader.read(upToCount: count), data.count == count else {
                throw EncryptionError.invalidData
            }
            return data
        }

        let magic = try readExactly(chunkMagic.count)
        guard magic == chunkMagic else {
            if isCancelled() { throw CancellationError() }
            let size = try reader.seekToEnd()
            guard size <= UInt64(maxFileSize), size <= UInt64(limit) + 44 else { throw FileStorageError.fileTooLarge }
            let encryptedData = try Data(contentsOf: inputURL, options: .mappedIfSafe)
            let decrypted = try decrypt(encryptedData: encryptedData, password: password)
            if isCancelled() { throw CancellationError() }
            try consume(decrypted)
            return
        }

        guard try readExactly(1).first == chunkVersion, try readExactly(1).first == 0 else {
            throw EncryptionError.invalidData
        }
        // The v1 header stores the chunk size in whole KiB, saturating at UInt16.max.
        let indicator = UInt16(bigEndianData: try readExactly(2))
        guard indicator > 0 else { throw EncryptionError.invalidData }
        let maximumLength = indicator == UInt16.max ? 64 * 1024 * 1024 : (Int(indicator) + 1) * 1024 - 1
        let salt = try readExactly(saltLength)
        let key = try deriveKey(from: password, salt: salt)
        var remaining = limit
        var authenticated = false
        while true {
            if isCancelled() { throw CancellationError() }
            let length = Int(UInt32(bigEndianData: try readExactly(4)))
            if length == 0 {
                // EOF is not a terminator. Reject missing, premature or duplicate markers.
                guard authenticated, try reader.read(upToCount: 1)?.isEmpty != false else {
                    throw EncryptionError.invalidData
                }
                break
            }
            guard length <= maximumLength, length <= remaining else { throw EncryptionError.invalidData }
            remaining -= length
            try autoreleasepool {
                let iv = try readExactly(ivLength)
                let tag = try readExactly(tagLength)
                let ciphertext = try readExactly(length)
                let plaintext: Data
                do {
                    let sealed = try AES.GCM.SealedBox(
                        nonce: AES.GCM.Nonce(data: iv), ciphertext: ciphertext, tag: tag)
                    plaintext = try AES.GCM.open(sealed, using: key)
                } catch {
                    throw EncryptionError.decryptionFailed(underlying: error)
                }
                try consume(plaintext)
                authenticated = true
            }
        }
    }

    /// Publish only a complete result. Existing sources and partial output are never substituted.
    private func writeProtectedFile(to url: URL, write: (FileHandle) throws -> Void) throws {
        let files = FileManager.default
        let staging = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        guard files.createFile(atPath: staging.path, contents: nil,
                               attributes: [.protectionKey: FileProtectionType.complete]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? files.removeItem(at: staging) }
        let writer = try FileHandle(forWritingTo: staging)
        do {
            try write(writer)
            try writer.close()
            try Task.checkCancellation()
            try files.moveItem(at: staging, to: url)
        } catch {
            try? writer.close()
            throw error
        }
    }

    // MARK: - Private Methods

    /// 获取可用存储空间
    private func getFreeSpace() throws -> Int64 {
        let fileURL = URL(fileURLWithPath: NSHomeDirectory())
        do {
            let values = try fileURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let capacity = values.volumeAvailableCapacityForImportantUsage {
                return capacity
            }
            // Fallback to volumeAvailableCapacityKey
            let fallbackValues = try fileURL.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            return Int64(fallbackValues.volumeAvailableCapacity ?? 0)
        } catch {
            throw EncryptionError.ioError(underlying: error)
        }
    }

    /// 生成随机盐值
    private func generateSalt() -> Data {
        var salt = Data(count: saltLength)
        _ = salt.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, saltLength, bytes.baseAddress!)
        }
        return salt
    }

    /// 生成随机IV（初始化向量）
    private func generateIV() -> Data {
        var iv = Data(count: ivLength)
        _ = iv.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, ivLength, bytes.baseAddress!)
        }
        return iv
    }

    /// 从密码派生加密密钥（使用PBKDF2）
    /// - Parameters:
    ///   - password: 用户密码
    ///   - salt: 盐值
    /// - Returns: 256位对称密钥
    /// - Throws: EncryptionError
    func deriveKey(from password: String, salt: Data) throws -> SymmetricKey {
        guard let passwordData = password.data(using: .utf8) else {
            throw EncryptionError.invalidPassword
        }

        // 使用PBKDF2派生密钥
        // 参数：10万次迭代，SHA-256哈希，32字节输出（256位）
        let derivedKey = try deriveKeyPBKDF2(
            password: passwordData,
            salt: salt,
            iterations: iterations,
            keyLength: 32
        )

        return SymmetricKey(data: derivedKey)
    }

    /// Portable backups have their own versioned KDF, independent of local v1 envelopes.
    func backupKey(password: String, salt: Data) throws -> SymmetricKey {
        guard !password.isEmpty, password.utf8.count <= 1024, salt.count == 16 else {
            throw EncryptionError.invalidPassword
        }
        let bytes = try deriveKeyPBKDF2(password: Data(password.utf8), salt: salt, iterations: 600_000, keyLength: 32)
        return SymmetricKey(data: bytes)
    }

    /// PBKDF2密钥派生
    private func deriveKeyPBKDF2(
        password: Data,
        salt: Data,
        iterations: Int,
        keyLength: Int
    ) throws -> Data {
        var derivedKeyData = Data(count: keyLength)

        let result = derivedKeyData.withUnsafeMutableBytes { derivedKeyBytes in
            salt.withUnsafeBytes { saltBytes in
                password.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.baseAddress?.assumingMemoryBound(to: Int8.self),
                        password.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedKeyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        keyLength
                    )
                }
            }
        }

        guard result == kCCSuccess else {
            throw EncryptionError.keyDerivationFailed
        }

        return derivedKeyData
    }
}

nonisolated private extension FixedWidthInteger {
    var bigEndianData: Data {
        var value = bigEndian
        return Data(bytes: &value, count: MemoryLayout<Self>.size)
    }

    init(bigEndianData data: Data) {
        let count = Swift.min(data.count, MemoryLayout<Self>.size)
        var value: Self = 0
        _ = withUnsafeMutableBytes(of: &value) { buffer in
            buffer.copyBytes(from: data.prefix(count))
        }
        self = Self(bigEndian: value)
    }
}

// CCKeyDerivationPBKDF 需要 CommonCrypto
// 已在上面的实现中使用
