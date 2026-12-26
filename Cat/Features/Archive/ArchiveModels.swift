import Foundation
import Darwin

nonisolated enum ArchiveOperation: String, Sendable, CaseIterable {
    case compress = "compress"
    case zip = "compress-zip"
    case sevenZip = "compress-7z"
    case tarGzip = "compress-targz"
    case encryptedZip = "compress-zip-encrypted"
    case encryptedSevenZip = "compress-7z-encrypted"
    case dmg = "compress-dmg"
    case encryptedDmg = "compress-dmg-encrypted"
    case extract = "extract"
    case autoExtract = "auto-extract"
    case extractAndDelete = "extract-and-delete"

    var title: String {
        let key = switch self {
        case .compress: "Compress…"
        case .zip: "Compress to ZIP"
        case .sevenZip: "Compress to 7Z"
        case .tarGzip: "Compress to TAR.GZ"
        case .encryptedZip: "Compress to Encrypted ZIP…"
        case .encryptedSevenZip: "Compress to Encrypted 7Z…"
        case .dmg, .encryptedDmg: "Create Disk Image"
        case .extract: "Extract Here"
        case .autoExtract: "Auto Extract"
        case .extractAndDelete: "Extract and Delete Archive"
        }
        return AppLocalization.localized(key)
    }

    var fileExtension: String {
        switch self {
        case .tarGzip: "tar.gz"
        case .sevenZip, .encryptedSevenZip: "7z"
        case .dmg, .encryptedDmg: "dmg"
        default: "zip"
        }
    }

    var isEncryptedCompression: Bool { self == .encryptedZip || self == .encryptedSevenZip || self == .encryptedDmg }
    var isDiskImage: Bool { self == .dmg || self == .encryptedDmg }
    var isExtraction: Bool { RCAction.archiveExtractionIDs.contains(rawValue) }
}

nonisolated enum ArchiveCompressionFormat: String, CaseIterable, Sendable {
    case zip = "ZIP"
    case sevenZip = "7Z"
    case tarGzip = "TAR.GZ"
    case dmg = "DMG"

    static var archiveFormats: [Self] { allCases.filter { $0 != .dmg } }
    var supportsVolumes: Bool { self == .zip || self == .sevenZip }
    var supportsPassword: Bool { self != .tarGzip }

    func operation(encrypted: Bool) -> ArchiveOperation {
        switch self {
        case .zip: encrypted ? .encryptedZip : .zip
        case .sevenZip: encrypted ? .encryptedSevenZip : .sevenZip
        case .tarGzip: .tarGzip
        case .dmg: encrypted ? .encryptedDmg : .dmg
        }
    }
}

nonisolated enum ArchiveDiskImageFormat: String, CaseIterable, Sendable {
    case lzfse = "ULFO", zlib = "UDZO", lzma = "ULMO", readOnly = "UDRO"

    var title: String {
        switch self {
        case .lzfse: "ULFO (LZFSE)"
        case .zlib: "UDZO (Zlib)"
        case .lzma: "ULMO (LZMA)"
        case .readOnly: AppLocalization.localized("UDRO (Uncompressed)")
        }
    }
}

nonisolated enum ArchiveCompressionLevel: Int, CaseIterable, Sendable {
    case store = 0, fastest = 1, fast = 3, normal = 5, maximum = 9

    /// Store mode is deliberately available only from the configurable
    /// compression window. Direct Finder actions keep using a real compression
    /// level so their existing size/speed behaviour does not change.
    static let defaultCases: [Self] = [.fastest, .fast, .normal, .maximum]

    static func loadDefault(from defaults: UserDefaults) -> Self {
        guard defaults.object(forKey: "archiveCompressionLevel") != nil,
              let level = Self(rawValue: defaults.integer(forKey: "archiveCompressionLevel")),
              defaultCases.contains(level) else { return .normal }
        return level
    }

    var title: String {
        let key = switch self {
        case .store: "Store Only"
        case .fastest: "Fastest"
        case .fast: "Fast"
        case .normal: "Normal"
        case .maximum: "Maximum"
        }
        return AppLocalization.localized(key)
    }
}

nonisolated enum ArchiveVolumeUnit: String, CaseIterable, Sendable {
    case bytes = "B", kibibytes = "KiB", mebibytes = "MiB", gibibytes = "GiB"

    var multiplier: UInt64 {
        switch self {
        case .bytes: 1
        case .kibibytes: 1_024
        case .mebibytes: 1_048_576
        case .gibibytes: 1_073_741_824
        }
    }

    func bytes(for text: String) -> UInt64? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = UInt64(text) else { return nil }
        let (bytes, overflow) = value.multipliedReportingOverflow(by: multiplier)
        return !overflow && bytes > 0 && bytes <= Int64.max ? bytes : nil
    }
}

nonisolated enum ArchiveVolumePreset: CaseIterable, Sendable {
    case cd, dvd, fat32, custom

    var title: String {
        switch self {
        case .cd: "CD (700 MiB)"
        case .dvd: "DVD (4.7 GB)"
        case .fat32: "FAT32 (4 GiB − 1 B)"
        case .custom: AppLocalization.localized("Custom Size")
        }
    }

    var bytes: UInt64? {
        switch self {
        case .cd: 700 * 1_048_576
        case .dvd: 4_700_000_000
        case .fat32: 4_294_967_295
        case .custom: nil
        }
    }
}

nonisolated struct ArchiveCompressionSettings: Sendable {
    static let defaultExclusionList = ".DS_Store\n__MACOSX"
    static var maximumThreadCount: Int { max(1, ProcessInfo.processInfo.activeProcessorCount) }

    var excludeFiles = false
    var exclusionList = defaultExclusionList
    /// Zero selects the available logical CPU count.
    var threadCount = 0
    var excludeMacResourceFiles = false

    var effectiveThreadCount: Int {
        threadCount <= 0 ? Self.maximumThreadCount : min(threadCount, Self.maximumThreadCount)
    }

    var parallelZIPThreadCount: Int {
        threadCount <= 0 ? min(4, Self.maximumThreadCount) : effectiveThreadCount
    }

    var exclusionPatterns: [String] {
        let list = (excludeFiles ? exclusionList : "")
            + (excludeMacResourceFiles ? "\n.DS_Store\n__MACOSX\n._*" : "")
        var seen = Set<String>()
        return list.components(separatedBy: .newlines).compactMap { line in
            let pattern = line.trimmingCharacters(in: .whitespaces)
            guard !pattern.isEmpty, !pattern.contains("\0"), seen.insert(pattern).inserted else { return nil }
            return pattern
        }
    }

    static func load(from defaults: UserDefaults) -> Self {
        Self(excludeFiles: defaults.bool(forKey: "archiveExcludeFiles"),
             exclusionList: defaults.string(forKey: "archiveExclusionList") ?? defaultExclusionList,
             threadCount: defaults.integer(forKey: "archiveCompressionThreads"))
    }
}

nonisolated struct ArchiveRequest: Sendable {
    let operation: ArchiveOperation
    let urls: [URL]
    var error: String? = nil
    var compressionLevel: ArchiveCompressionLevel? = nil
    var volumeSize: UInt64? = nil
    /// nil retains the tool's default for direct compression shortcuts.
    var solid: Bool? = nil
    var verifyAfterCompression = false
    /// Destructive compression shortcuts remove inputs only after the staged
    /// archive has passed verification and the finished output is published.
    var deletesSourcesAfterSuccess = false
    var excludeMacResourceFiles: Bool? = nil
    var zipUsesAES256 = true
    var encryptFileNames = true
    var windowsSelfExtracting = false
    var diskImageFormat = ArchiveDiskImageFormat.lzfse
    var volumeName = ""
}

nonisolated enum ArchiveError: LocalizedError, Equatable {
    case sourceDeletionFailed(output: URL, detail: String)
    case verificationFailed(String)
    case protectedDirectory(String)
    case invalidSelection, notArchive, configurationRequired, passwordRequired, incorrectPassword, invalidPassword, invalidZIPPassword, encryptionNotSupported, invalidVolumeSize, splittingNotSupported, solidNotSupported, toolUnavailable, failed(String)

    var errorDescription: String? {
        switch self {
        case .protectedDirectory(let path):
            String(format: AppLocalization.localized("Protected system folders cannot be deleted: %@"), path)
        case .verificationFailed(let detail):
            AppLocalization.localized("Archive verification failed. No archive was saved.") + "\n" + detail
        case .sourceDeletionFailed(_, let detail):
            AppLocalization.localized("The output was created, but the source files could not be deleted.") + "\n" + detail
        case .configurationRequired:
            AppLocalization.localized("Choose compression options before creating the archive.")
        case .invalidSelection:
            AppLocalization.localized("Select files or folders from the same directory to compress.")
        case .notArchive:
            AppLocalization.localized("Select a supported archive to extract.")
        case .passwordRequired:
            AppLocalization.localized("This archive requires a password.")
        case .incorrectPassword:
            AppLocalization.localized("The password is incorrect. Please try again.")
        case .invalidPassword:
            AppLocalization.localized("Use a non-empty password of up to 1,024 UTF-8 bytes without line breaks or null characters.")
        case .invalidZIPPassword:
            AppLocalization.localized("ZIP passwords must use 1–99 printable ASCII characters. Use Encrypted 7Z for other characters.")
        case .encryptionNotSupported:
            AppLocalization.localized("Choose Encrypted ZIP or Encrypted 7Z for password protection.")
        case .invalidVolumeSize:
            AppLocalization.localized("Enter a positive whole-number volume size within the supported range.")
        case .splittingNotSupported:
            AppLocalization.localized("Split volumes are available for ZIP and 7Z only.")
        case .solidNotSupported:
            AppLocalization.localized("Solid compression is available for 7Z only.")
        case .toolUnavailable:
            AppLocalization.localized("The bundled archive tool is missing. Please reinstall Cat.")
        case .failed(let detail):
            AppLocalization.localized("The archive operation failed. The archive may be damaged or unsupported.") + "\n" + detail
        }
    }
}
