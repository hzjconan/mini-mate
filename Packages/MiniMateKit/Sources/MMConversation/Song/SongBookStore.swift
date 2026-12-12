import CryptoKit
import Foundation
import MMAudio

public enum SongBookError: Error, Sendable, Equatable {
    case duplicateID(UUID)
    case notFound(UUID)
    case hashMismatch(expected: String, actual: String)
    case emptyAudio
    case invalidAudioFileName(String)
    case ioFailure(String)
}

public protocol SongBookStore: Sendable {
    func list() throws -> [SongRecord]
    func audioURL(for id: UUID) throws -> URL
    func loadAudio(for id: UUID) throws -> AudioChunk
    func insert(_ record: SongRecord, audio: AudioChunk) throws
    func markPerformed(_ id: UUID, at date: Date, completed: Bool) throws
    func mostRecent() throws -> SongRecord?
    func delete(_ id: UUID) throws
    func deleteAll() throws
    func totalBytes() throws -> Int64
}

public extension SongBookStore {
    func loadAudio(for id: UUID) throws -> AudioChunk {
        let url = try audioURL(for: id)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw SongBookError.ioFailure(error.localizedDescription)
        }
        do {
            return try WAVCodec.decodePCM16MonoWAV(data)
        } catch {
            throw SongBookError.ioFailure("WAV decoding failed")
        }
    }
}

public enum SongAudioHash {
    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

private struct SongBookIndexDocument: Codable, Sendable, Equatable {
    var schemaVersion: Int
    var songs: [SongRecord]

    init(schemaVersion: Int = 1, songs: [SongRecord] = []) {
        self.schemaVersion = schemaVersion
        self.songs = songs
    }
}

private func sortSongRecords(_ records: [SongRecord]) -> [SongRecord] {
    records.sorted { lhs, rhs in
        if lhs.lastPerformedAt != rhs.lastPerformedAt {
            return lhs.lastPerformedAt > rhs.lastPerformedAt
        }
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt > rhs.createdAt
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

private func isSafeAudioFileName(_ name: String) -> Bool {
    guard !name.isEmpty,
          !name.contains("/"),
          !name.contains("\\"),
          !name.contains(".."),
          !name.hasPrefix(".")
    else {
        return false
    }
    return true
}

// MARK: - FileSongBookStore (SB-1–SB-10)

public final class FileSongBookStore: SongBookStore, @unchecked Sendable {
    public let rootURL: URL
    private let audioDirectoryURL: URL
    private let indexFileURL: URL
    private let lock = NSLock()
    private var recordsByID: [UUID: SongRecord] = [:]
    private var _droppedMissingAudioCount = 0
    private var _corruptIndexBackupCount = 0

    /// 供测试或诊断查看启动修复计数。
    public var droppedMissingAudioCount: Int {
        lock.withLock { _droppedMissingAudioCount }
    }

    public var corruptIndexBackupCount: Int {
        lock.withLock { _corruptIndexBackupCount }
    }

    public init(root: URL) throws {
        self.rootURL = root
        self.audioDirectoryURL = root.appendingPathComponent("audio", isDirectory: true)
        self.indexFileURL = root.appendingPathComponent("index.json", isDirectory: false)
        try loadAndRepair()
    }

    public func list() throws -> [SongRecord] {
        lock.withLock {
            sortSongRecords(Array(recordsByID.values))
        }
    }

    public func audioURL(for id: UUID) throws -> URL {
        try lock.withLock {
            guard let record = recordsByID[id] else {
                throw SongBookError.notFound(id)
            }
            return audioDirectoryURL.appendingPathComponent(record.audioFileName, isDirectory: false)
        }
    }

    public func insert(_ record: SongRecord, audio: AudioChunk) throws {
        guard !audio.samples.isEmpty else {
            throw SongBookError.emptyAudio
        }
        guard isSafeAudioFileName(record.audioFileName) else {
            throw SongBookError.invalidAudioFileName(record.audioFileName)
        }

        let wavData: Data
        do {
            wavData = try WAVCodec.encodeWAV(audio)
        } catch {
            throw SongBookError.ioFailure("WAV encoding failed")
        }

        let actualHash = SongAudioHash.sha256Hex(of: wavData)
        let expectedHash = record.provenance.audioSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard actualHash == expectedHash else {
            throw SongBookError.hashMismatch(expected: expectedHash, actual: actualHash)
        }

        try lock.withLock {
            if recordsByID[record.id] != nil {
                throw SongBookError.duplicateID(record.id)
            }

            let fm = FileManager.default
            try ensureDirectoriesLocked(fm: fm)

            let stagingAudioURL = audioDirectoryURL.appendingPathComponent(".staging-\(UUID().uuidString).wav")
            let stagingIndexURL = rootURL.appendingPathComponent(".staging-index-\(UUID().uuidString).json")
            let finalAudioURL = audioDirectoryURL.appendingPathComponent(record.audioFileName, isDirectory: false)

            var movedAudio = false
            do {
                try wavData.write(to: stagingAudioURL, options: [.atomic])

                var updated = recordsByID
                updated[record.id] = record
                let indexData = try encodeIndex(sortSongRecords(Array(updated.values)))
                try indexData.write(to: stagingIndexURL, options: [.atomic])

                if fm.fileExists(atPath: finalAudioURL.path) {
                    try fm.removeItem(at: finalAudioURL)
                }
                try fm.moveItem(at: stagingAudioURL, to: finalAudioURL)
                movedAudio = true

                _ = try fm.replaceItemAt(indexFileURL, withItemAt: stagingIndexURL)
                recordsByID = updated
            } catch let bookError as SongBookError {
                try? fm.removeItem(at: stagingAudioURL)
                try? fm.removeItem(at: stagingIndexURL)
                if movedAudio {
                    try? fm.removeItem(at: finalAudioURL)
                }
                throw bookError
            } catch {
                try? fm.removeItem(at: stagingAudioURL)
                try? fm.removeItem(at: stagingIndexURL)
                if movedAudio {
                    try? fm.removeItem(at: finalAudioURL)
                }
                throw SongBookError.ioFailure(error.localizedDescription)
            }
        }
    }

    public func markPerformed(_ id: UUID, at date: Date, completed: Bool) throws {
        try lock.withLock {
            guard var record = recordsByID[id] else {
                throw SongBookError.notFound(id)
            }
            record.lastPerformedAt = date
            if completed {
                record.completedOnce = true
            }
            var updated = recordsByID
            updated[id] = record
            try writeIndexAtomicallyLocked(sortSongRecords(Array(updated.values)))
            recordsByID = updated
        }
    }

    public func mostRecent() throws -> SongRecord? {
        try list().first
    }

    public func delete(_ id: UUID) throws {
        try lock.withLock {
            guard let record = recordsByID[id] else {
                throw SongBookError.notFound(id)
            }
            var updated = recordsByID
            updated.removeValue(forKey: id)
            try writeIndexAtomicallyLocked(sortSongRecords(Array(updated.values)))
            recordsByID = updated
            let audioPath = audioDirectoryURL.appendingPathComponent(record.audioFileName, isDirectory: false)
            try? FileManager.default.removeItem(at: audioPath)
        }
    }

    public func deleteAll() throws {
        try lock.withLock {
            let fm = FileManager.default
            if fm.fileExists(atPath: rootURL.path) {
                try fm.removeItem(at: rootURL)
            }
            try ensureDirectoriesLocked(fm: fm)
            try writeIndexAtomicallyLocked([])
            recordsByID = [:]
        }
    }

    public func totalBytes() throws -> Int64 {
        lock.withLock {
            let fm = FileManager.default
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else {
                return 0
            }
            var total: Int64 = 0
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true,
                      let size = values.fileSize
                else {
                    continue
                }
                total += Int64(size)
            }
            return total
        }
    }

    // MARK: - Startup Load & Repair (SB-5)

    private func loadAndRepair() throws {
        try lock.withLock {
            let fm = FileManager.default
            try ensureDirectoriesLocked(fm: fm)

            // 清理根目录遗留 staging index 文件
            if let rootItems = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) {
                for item in rootItems where item.lastPathComponent.hasPrefix(".staging-") {
                    try? fm.removeItem(at: item)
                }
            }

            var loadedSongs: [SongRecord] = []
            var needsRewriteIndex = false

            if fm.fileExists(atPath: indexFileURL.path) {
                do {
                    let data = try Data(contentsOf: indexFileURL)
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    let doc = try decoder.decode(SongBookIndexDocument.self, from: data)
                    loadedSongs = doc.songs
                } catch {
                    let stamp = Int64(Date().timeIntervalSince1970)
                    let backupURL = rootURL.appendingPathComponent("index.corrupt-\(stamp)-\(UUID().uuidString.prefix(6)).json")
                    try? fm.moveItem(at: indexFileURL, to: backupURL)
                    _corruptIndexBackupCount += 1
                    loadedSongs = []
                    needsRewriteIndex = true
                }
            } else {
                needsRewriteIndex = true
            }

            // 剔除录音缺失或非法文件名的条目
            var validRecords: [UUID: SongRecord] = [:]
            var referencedFileNames = Set<String>()
            for record in loadedSongs {
                guard isSafeAudioFileName(record.audioFileName) else {
                    _droppedMissingAudioCount += 1
                    needsRewriteIndex = true
                    continue
                }
                let audioPath = audioDirectoryURL.appendingPathComponent(record.audioFileName, isDirectory: false)
                guard fm.fileExists(atPath: audioPath.path) else {
                    _droppedMissingAudioCount += 1
                    needsRewriteIndex = true
                    continue
                }
                validRecords[record.id] = record
                referencedFileNames.insert(record.audioFileName)
            }

            // 清理 audio/ 中的孤儿文件与 staging 文件
            if let audioItems = try? fm.contentsOfDirectory(at: audioDirectoryURL, includingPropertiesForKeys: nil) {
                for item in audioItems {
                    let name = item.lastPathComponent
                    if name.hasPrefix(".staging-") || !referencedFileNames.contains(name) {
                        try? fm.removeItem(at: item)
                    }
                }
            }

            recordsByID = validRecords
            if needsRewriteIndex {
                try writeIndexAtomicallyLocked(sortSongRecords(Array(validRecords.values)))
            }
        }
    }

    private func ensureDirectoriesLocked(fm: FileManager) throws {
        try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: audioDirectoryURL, withIntermediateDirectories: true)
    }

    private func encodeIndex(_ songs: [SongRecord]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(SongBookIndexDocument(schemaVersion: 1, songs: songs))
    }

    private func writeIndexAtomicallyLocked(_ songs: [SongRecord]) throws {
        let fm = FileManager.default
        try ensureDirectoriesLocked(fm: fm)
        let stagingIndexURL = rootURL.appendingPathComponent(".staging-index-\(UUID().uuidString).json")
        do {
            let data = try encodeIndex(songs)
            try data.write(to: stagingIndexURL, options: [.atomic])
            _ = try fm.replaceItemAt(indexFileURL, withItemAt: stagingIndexURL)
        } catch {
            try? fm.removeItem(at: stagingIndexURL)
            throw SongBookError.ioFailure(error.localizedDescription)
        }
    }
}

// MARK: - InMemorySongBookStore

public final class InMemorySongBookStore: SongBookStore, @unchecked Sendable {
    private let lock = NSLock()
    private var recordsByID: [UUID: SongRecord] = [:]
    private var wavDataByID: [UUID: Data] = [:]
    private let baseURL: URL

    public init(baseURL: URL = URL(fileURLWithPath: "/in-memory-songbook", isDirectory: true)) {
        self.baseURL = baseURL
    }

    public func list() throws -> [SongRecord] {
        lock.withLock {
            sortSongRecords(Array(recordsByID.values))
        }
    }

    public func audioURL(for id: UUID) throws -> URL {
        try lock.withLock {
            guard let record = recordsByID[id] else {
                throw SongBookError.notFound(id)
            }
            return baseURL.appendingPathComponent("audio", isDirectory: true)
                .appendingPathComponent(record.audioFileName, isDirectory: false)
        }
    }

    public func loadAudio(for id: UUID) throws -> AudioChunk {
        let wavData: Data = try lock.withLock {
            guard let data = wavDataByID[id] else {
                throw SongBookError.notFound(id)
            }
            return data
        }
        do {
            return try WAVCodec.decodePCM16MonoWAV(wavData)
        } catch {
            throw SongBookError.ioFailure("WAV decoding failed")
        }
    }

    public func insert(_ record: SongRecord, audio: AudioChunk) throws {
        guard !audio.samples.isEmpty else {
            throw SongBookError.emptyAudio
        }
        guard isSafeAudioFileName(record.audioFileName) else {
            throw SongBookError.invalidAudioFileName(record.audioFileName)
        }
        let wavData = try WAVCodec.encodeWAV(audio)
        let actualHash = SongAudioHash.sha256Hex(of: wavData)
        let expectedHash = record.provenance.audioSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard actualHash == expectedHash else {
            throw SongBookError.hashMismatch(expected: expectedHash, actual: actualHash)
        }
        try lock.withLock {
            if recordsByID[record.id] != nil {
                throw SongBookError.duplicateID(record.id)
            }
            recordsByID[record.id] = record
            wavDataByID[record.id] = wavData
        }
    }

    public func markPerformed(_ id: UUID, at date: Date, completed: Bool) throws {
        try lock.withLock {
            guard var record = recordsByID[id] else {
                throw SongBookError.notFound(id)
            }
            record.lastPerformedAt = date
            if completed {
                record.completedOnce = true
            }
            recordsByID[id] = record
        }
    }

    public func mostRecent() throws -> SongRecord? {
        try list().first
    }

    public func delete(_ id: UUID) throws {
        try lock.withLock {
            guard recordsByID.removeValue(forKey: id) != nil else {
                throw SongBookError.notFound(id)
            }
            wavDataByID.removeValue(forKey: id)
        }
    }

    public func deleteAll() throws {
        lock.withLock {
            recordsByID.removeAll()
            wavDataByID.removeAll()
        }
    }

    public func totalBytes() throws -> Int64 {
        lock.withLock {
            wavDataByID.values.reduce(0) { $0 + Int64($1.count) }
        }
    }
}
