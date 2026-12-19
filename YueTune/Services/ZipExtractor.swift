import Foundation
import Compression
import CryptoKit

/// Errors thrown by the dependency-free ZIP reader.
enum ZipExtractError: LocalizedError {
    case invalidArchive(String)
    case unsupportedCompression(Int)
    case pathTraversal(String)
    case symbolicLinkNotAllowed(String)
    case corruptedEntry(String)
    case decompressionFailed(String)
    case checksumMismatch(String)
    case fileTooLarge(String)
    case sha256Mismatch(expected: String, actual: String)
    case emptyArchive

    var errorDescription: String? {
        switch self {
        case .invalidArchive(let reason):
            return "ZIP 包无效：\(reason)"
        case .unsupportedCompression(let method):
            return "不支持的压缩方式：\(method)"
        case .pathTraversal(let name):
            return "检测到不安全的路径：\(name)"
        case .symbolicLinkNotAllowed(let name):
            return "不支持符号链接条目：\(name)"
        case .corruptedEntry(let name):
            return "压缩条目已损坏：\(name)"
        case .decompressionFailed(let name):
            return "解压失败：\(name)"
        case .checksumMismatch(let name):
            return "CRC32 校验失败：\(name)"
        case .fileTooLarge(let name):
            return "条目体积超出限制：\(name)"
        case .sha256Mismatch(let expected, let actual):
            return "SHA256 校验失败（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…）"
        case .emptyArchive:
            return "ZIP 包为空"
        }
    }
}

/// One extracted file from a ZIP archive.
struct ZipEntry: Equatable {
    let name: String
    let isDirectory: Bool
    let compressionMethod: UInt16
    let uncompressedSize: Int
    let data: Data
}

/// Minimal pure-Swift ZIP reader supporting stored (method 0) and deflate
/// (method 8) entries using Apple's built-in `Compression` framework.
enum ZipExtractor {
    static let eocdSignature: UInt32 = 0x06054b50
    static let centralDirectorySignature: UInt32 = 0x02014b50
    static let localFileHeaderSignature: UInt32 = 0x04034b50
    static let maxEntrySize = 64 * 1024 * 1024
    static let maxEntries = 4096
    static let maxTotalSize = 128 * 1024 * 1024

    // MARK: - Public API

    /// Parses every file entry of a ZIP archive in memory.
    static func extractEntries(from data: Data) throws -> [ZipEntry] {
        guard !data.isEmpty else { throw ZipExtractError.emptyArchive }
        guard let eocdOffset = findEndOfCentralDirectory(in: data) else {
            throw ZipExtractError.invalidArchive("找不到中央目录结束记录")
        }
        let totalEntries = Int(readUInt16(data, eocdOffset + 10))
        let directorySize = Int(readUInt32(data, eocdOffset + 12))
        let directoryOffset = Int(readUInt32(data, eocdOffset + 16))
        guard totalEntries > 0 else { throw ZipExtractError.emptyArchive }
        guard totalEntries <= maxEntries else {
            throw ZipExtractError.invalidArchive("条目数量超出限制")
        }
        guard directoryOffset >= 0, directorySize >= 0,
              directoryOffset + directorySize <= data.count else {
            throw ZipExtractError.invalidArchive("中央目录越界")
        }

        var entries: [ZipEntry] = []
        var cursor = directoryOffset
        var totalExtracted = 0
        for _ in 0..<totalEntries {
            guard cursor + 46 <= data.count,
                  readUInt32(data, cursor) == centralDirectorySignature else {
                throw ZipExtractError.invalidArchive("中央目录记录无效")
            }
            let flags = readUInt16(data, cursor + 8)
            let method = readUInt16(data, cursor + 10)
            let expectedCRC = readUInt32(data, cursor + 16)
            let compressedSize = Int(readUInt32(data, cursor + 20))
            let uncompressedSize = Int(readUInt32(data, cursor + 24))
            let nameLength = Int(readUInt16(data, cursor + 28))
            let extraLength = Int(readUInt16(data, cursor + 30))
            let commentLength = Int(readUInt16(data, cursor + 32))
            let externalAttributes = readUInt32(data, cursor + 38)
            let localHeaderOffset = Int(readUInt32(data, cursor + 42))
            let nameStart = cursor + 46
            guard nameStart + nameLength <= data.count else {
                throw ZipExtractError.invalidArchive("条目名称越界")
            }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLength))
            let name = decodeName(nameData, isUTF8: (flags & 0x0800) != 0)
            cursor = nameStart + nameLength + extraLength + commentLength

            guard !name.isEmpty else {
                throw ZipExtractError.invalidArchive("存在空名称条目")
            }
            guard isValidEntryName(name) else {
                throw ZipExtractError.pathTraversal(name)
            }

            let isDirectory = name.hasSuffix("/")
            let unixMode = (externalAttributes >> 16) & 0xF000
            if !isDirectory && unixMode == 0xA000 {
                throw ZipExtractError.symbolicLinkNotAllowed(name)
            }
            if isDirectory {
                continue
            }
            guard method == 0 || method == 8 else {
                throw ZipExtractError.unsupportedCompression(Int(method))
            }
            guard uncompressedSize <= maxEntrySize else {
                throw ZipExtractError.fileTooLarge(name)
            }
            guard localHeaderOffset >= 0, localHeaderOffset + 30 <= data.count,
                  readUInt32(data, localHeaderOffset) == localFileHeaderSignature else {
                throw ZipExtractError.corruptedEntry(name)
            }
            let localNameLength = Int(readUInt16(data, localHeaderOffset + 26))
            let localExtraLength = Int(readUInt16(data, localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLength + localExtraLength
            guard dataStart >= 0, compressedSize >= 0, dataStart + compressedSize <= data.count else {
                throw ZipExtractError.corruptedEntry(name)
            }
            let compressedData = data.subdata(in: dataStart..<(dataStart + compressedSize))

            let output: Data
            switch method {
            case 0:
                output = compressedData
            case 8:
                output = try inflateRaw(compressedData, expectedSize: uncompressedSize, entryName: name)
            default:
                throw ZipExtractError.unsupportedCompression(Int(method))
            }
            if uncompressedSize > 0, output.count != uncompressedSize {
                throw ZipExtractError.corruptedEntry(name)
            }
            guard output.count <= maxEntrySize else {
                throw ZipExtractError.fileTooLarge(name)
            }
            if expectedCRC != 0, crc32(output) != expectedCRC {
                throw ZipExtractError.checksumMismatch(name)
            }
            totalExtracted += output.count
            guard totalExtracted <= maxTotalSize else {
                throw ZipExtractError.fileTooLarge(name)
            }
            entries.append(
                ZipEntry(
                    name: name,
                    isDirectory: false,
                    compressionMethod: method,
                    uncompressedSize: output.count,
                    data: output
                )
            )
        }
        guard !entries.isEmpty else { throw ZipExtractError.emptyArchive }
        return entries
    }

    /// Extracts a ZIP archive to `destination`, refusing any path that could
    /// escape the destination directory. Returns the written relative paths.
    @discardableResult
    static func extract(from data: Data, to destination: URL) throws -> [String] {
        let entries = try extractEntries(from: data)
        let fileManager = FileManager.default
        let root = destination.standardizedFileURL
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var written: [String] = []
        for entry in entries {
            guard isValidEntryName(entry.name) else {
                throw ZipExtractError.pathTraversal(entry.name)
            }
            let normalized = entry.name.replacingOccurrences(of: "\\", with: "/")
            let targetURL = root.appendingPathComponent(normalized).standardizedFileURL
            let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            guard targetURL.path.hasPrefix(rootPrefix) else {
                throw ZipExtractError.pathTraversal(entry.name)
            }
            let parent = targetURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            try entry.data.write(to: targetURL, options: .atomic)
            written.append(normalized)
        }
        return written
    }

    // MARK: - Validation helpers

    /// Rejects absolute paths, `..` traversal, backslashes and NUL bytes.
    static func isValidEntryName(_ rawName: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        guard !name.hasPrefix("/") else { return false }
        guard !name.hasPrefix("\\") else { return false }
        guard !name.contains("\\") else { return false }
        guard !name.contains("\u{0}") else { return false }
        // Reject Windows drive prefixes such as C:/ or C:.
        if name.count >= 2 {
            let chars = Array(name.prefix(2))
            if chars[1] == ":", chars[0].isLetter { return false }
        }
        let components = name.split(separator: "/", omittingEmptySubsequences: false)
        for component in components {
            if component == ".." { return false }
            if component == "." { continue }
        }
        return true
    }

    static func isValidRelativePath(_ rawPath: String) -> Bool {
        guard isValidEntryName(rawPath) else { return false }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasSuffix("/") else { return false }
        return true
    }

    // MARK: - SHA256

    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(ofFileAt url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return sha256Hex(data)
    }

    /// Compares a package's SHA256 against the digest advertised by index.json.
    static func verifySHA256(data: Data, expected: String) throws {
        let normalizedExpected = expected
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalizedExpected.isEmpty else { return }
        let actual = sha256Hex(data)
        guard actual == normalizedExpected else {
            throw ZipExtractError.sha256Mismatch(expected: normalizedExpected, actual: actual)
        }
    }

    // MARK: - CRC32

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xEDB88320
                } else {
                    crc >>= 1
                }
            }
        }
        return crc ^ 0xFFFFFFFF
    }

    // MARK: - Inflate

    private static func inflateRaw(_ compressed: Data, expectedSize: Int, entryName: String) throws -> Data {
        if compressed.isEmpty { return Data() }
        guard expectedSize <= maxEntrySize else {
            throw ZipExtractError.fileTooLarge(entryName)
        }
        let source = [UInt8](compressed)
        let ceiling = max(expectedSize, 1024)
        var capacity = min(max(expectedSize, source.count * 4, 1024), maxEntrySize)
        let scratchSize = max(compression_decode_scratch_buffer_size(COMPRESSION_ZLIB), 1)
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: scratchSize, alignment: 1)
        defer { scratch.deallocate() }
        while capacity <= maxEntrySize {
            var destination = [UInt8](repeating: 0, count: capacity)
            let written = source.withUnsafeBufferPointer { srcPtr -> Int in
                destination.withUnsafeMutableBufferPointer { dstPtr -> Int in
                    guard let src = srcPtr.baseAddress, let dst = dstPtr.baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dst,
                        capacity,
                        src,
                        source.count,
                        scratch,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if written > 0 {
                return Data(destination.prefix(written))
            }
            if capacity >= maxEntrySize { break }
            capacity = min(capacity * 2, maxEntrySize)
            if capacity < ceiling { capacity = min(max(capacity, ceiling), maxEntrySize) }
        }
        throw ZipExtractError.decompressionFailed(entryName)
    }

    // MARK: - Binary helpers

    private static func findEndOfCentralDirectory(in data: Data) -> Int? {
        let count = data.count
        guard count >= 22 else { return nil }
        let maxComment = min(count - 22, 65535)
        let searchStart = count - 22 - maxComment
        var offset = count - 22
        while offset >= searchStart {
            if readUInt32(data, offset) == eocdSignature {
                let commentLength = Int(readUInt16(data, offset + 20))
                if offset + 22 + commentLength == count {
                    return offset
                }
                return offset
            }
            offset -= 1
        }
        return nil
    }

    private static func decodeName(_ data: Data, isUTF8: Bool) -> String {
        if isUTF8, let text = String(data: data, encoding: .utf8) {
            return text
        }
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        let start = data.startIndex + offset
        return UInt16(data[start]) | (UInt16(data[start + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        let start = data.startIndex + offset
        return UInt32(data[start])
            | (UInt32(data[start + 1]) << 8)
            | (UInt32(data[start + 2]) << 16)
            | (UInt32(data[start + 3]) << 24)
    }
}
