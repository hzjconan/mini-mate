import Foundation
import os
import MMAudio
import MMCore

public enum PresetCatalogError: Error, Sendable, Equatable, LocalizedError {
    case resourceNotFound(String)
    case invalidCatalog(String)

    public var errorDescription: String? {
        switch self {
        case .resourceNotFound(let name):
            return "未找到预置短句资源：\(name)"
        case .invalidCatalog(let reason):
            return "预置短句清单无效：\(reason)"
        }
    }
}

public struct PresetPhrase: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let category: String
    public let text: String
    public let emotion: EmotionTag

    public init(id: String, category: String, text: String, emotion: EmotionTag) {
        self.id = id
        self.category = category
        self.text = text
        self.emotion = emotion
    }
}

public struct PresetCatalog: Codable, Sendable, Equatable {
    public let catalogVersion: Int
    public let phrases: [PresetPhrase]

    public init(catalogVersion: Int, phrases: [PresetPhrase]) {
        self.catalogVersion = catalogVersion
        self.phrases = phrases
    }

    private static let logger = Logger(subsystem: "com.minimate.conversation", category: "PresetCatalog")

    public static let bundled: PresetCatalog = {
        do {
            return try loadBundled()
        } catch {
            logger.error("Failed to load bundled preset-phrases.json: \(SecretRedactor.sanitizedErrorMessage(error), privacy: .public)")
            return PresetCatalog(
                catalogVersion: 1,
                phrases: [
                    PresetPhrase(id: "filler.01", category: "filler", text: "嗯…我想想。", emotion: .neutral),
                    PresetPhrase(id: "offlineNotice.01", category: "offlineNotice", text: "网好像断了，不过我还在这儿陪你。", emotion: .concerned),
                    PresetPhrase(id: "offlineFallback.01", category: "offlineFallback", text: "这个等网好了我们再聊吧。", emotion: .gentle),
                ]
            )
        }
    }()

    public static func loadBundled() throws -> PresetCatalog {
        guard let url = Bundle.module.url(forResource: "preset-phrases", withExtension: "json") else {
            throw PresetCatalogError.resourceNotFound("preset-phrases.json")
        }
        let data = try Data(contentsOf: url)
        return try load(from: data)
    }

    public static func load(from data: Data) throws -> PresetCatalog {
        let decoded: PresetCatalog
        do {
            decoded = try JSONDecoder().decode(PresetCatalog.self, from: data)
        } catch {
            throw PresetCatalogError.invalidCatalog("JSON 解码失败：\(error.localizedDescription)")
        }
        try validate(decoded)
        return decoded
    }

    /// 合并外部目录扩展（预留给 `005` `photo.*` 等扩展清单）。
    public func merging(_ additional: PresetCatalog) throws -> PresetCatalog {
        let merged = PresetCatalog(
            catalogVersion: max(catalogVersion, additional.catalogVersion),
            phrases: phrases + additional.phrases
        )
        try Self.validate(merged)
        return merged
    }

    public func phrases(in category: String) -> [PresetPhrase] {
        phrases.filter { $0.category == category }
    }

    public func phrase(id: String) -> PresetPhrase? {
        phrases.first { $0.id == id }
    }

    public var orderedCategories: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for phrase in phrases {
            if seen.insert(phrase.category).inserted {
                result.append(phrase.category)
            }
        }
        return result
    }

    private static func validate(_ catalog: PresetCatalog) throws {
        guard catalog.catalogVersion > 0 else {
            throw PresetCatalogError.invalidCatalog("catalogVersion 必须大于 0")
        }
        guard !catalog.phrases.isEmpty else {
            throw PresetCatalogError.invalidCatalog("phrases 不能为空")
        }
        var seenIDs: Set<String> = []
        for phrase in catalog.phrases {
            let trimmedID = phrase.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty,
                  trimmedID == phrase.id,
                  !trimmedID.contains("/"),
                  !trimmedID.contains(".."),
                  !trimmedID.contains("\\")
            else {
                throw PresetCatalogError.invalidCatalog("非法短句 ID：\(phrase.id)")
            }
            guard seenIDs.insert(trimmedID).inserted else {
                throw PresetCatalogError.invalidCatalog("重复短句 ID：\(trimmedID)")
            }
            guard !phrase.category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PresetCatalogError.invalidCatalog("短句 \(trimmedID) 的 category 不能为空")
            }
            guard !phrase.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PresetCatalogError.invalidCatalog("短句 \(trimmedID) 的 text 不能为空")
            }
        }
    }
}

public struct PresetCacheIdentity: Sendable, Equatable, Codable {
    public let vendor: String
    public let voice: String
    public let catalogVersion: Int

    public init(vendor: String, voice: String, catalogVersion: Int) {
        self.vendor = vendor.trimmingCharacters(in: .whitespacesAndNewlines)
        self.voice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        self.catalogVersion = catalogVersion
    }
}

public enum PresetCacheStaleReason: String, Sendable, Equatable, Codable {
    case vendorChanged
    case voiceChanged
    case catalogVersionChanged
    case profileUnavailable
    case corrupted
}

public enum PresetCacheStatus: Sendable, Equatable {
    case ready
    case stale(PresetCacheStaleReason)
    case missing
    case partial(done: Int, total: Int)
}

public struct PresetCacheManifest: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public let fileName: String
        public let durationSeconds: TimeInterval

        public init(fileName: String, durationSeconds: TimeInterval) {
            self.fileName = fileName
            self.durationSeconds = durationSeconds
        }
    }

    public let vendor: String
    public let voice: String
    public let catalogVersion: Int
    public let sampleRate: Int
    public let generatedAt: Date
    public let entries: [String: Entry]

    public init(
        vendor: String,
        voice: String,
        catalogVersion: Int,
        sampleRate: Int,
        generatedAt: Date,
        entries: [String: Entry]
    ) {
        self.vendor = vendor
        self.voice = voice
        self.catalogVersion = catalogVersion
        self.sampleRate = sampleRate
        self.generatedAt = generatedAt
        self.entries = entries
    }
}

public actor PresetCacheStore {
    public static let targetSampleRate = 24_000
    private static let minimumWAVByteCount = 44

    public nonisolated let rootDirectory: URL
    public nonisolated let catalog: PresetCatalog

    private var preloadedChunks: [String: AudioChunk] = [:]
    private var loadedIdentity: PresetCacheIdentity?
    private var loadedManifest: PresetCacheManifest?
    private var lastSelectedIDByCategory: [String: String] = [:]

    public init(
        rootDirectory: URL? = nil,
        catalog: PresetCatalog = .bundled
    ) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = appSupport.appendingPathComponent("PresetPhrases", isDirectory: true)
        }
        self.catalog = catalog
    }

    public nonisolated var activeURL: URL {
        rootDirectory.appendingPathComponent("active", isDirectory: true)
    }

    public nonisolated var manifestURL: URL {
        activeURL.appendingPathComponent("manifest.json", isDirectory: false)
    }

    public nonisolated func makeStagingDirectoryURL() -> URL {
        rootDirectory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
    }

    public func status(
        for expected: PresetCacheIdentity?,
        inProgress: (done: Int, total: Int)? = nil
    ) -> PresetCacheStatus {
        if let inProgress {
            return .partial(done: inProgress.done, total: inProgress.total)
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: activeURL.path, isDirectory: &isDir), isDir.boolValue else {
            return .missing
        }
        guard let manifest = readActiveManifest() else {
            return .stale(.corrupted)
        }
        guard manifest.sampleRate == Self.targetSampleRate else {
            return .stale(.corrupted)
        }
        guard let expected else {
            return .stale(.profileUnavailable)
        }
        if manifest.vendor != expected.vendor {
            return .stale(.vendorChanged)
        }
        if manifest.voice != expected.voice {
            return .stale(.voiceChanged)
        }
        if manifest.catalogVersion != expected.catalogVersion {
            return .stale(.catalogVersionChanged)
        }

        var presentCount = 0
        for phrase in catalog.phrases {
            guard let entry = manifest.entries[phrase.id] else {
                continue
            }
            guard Self.isSafeFileName(entry.fileName) else {
                return .stale(.corrupted)
            }
            let fileURL = activeURL.appendingPathComponent(entry.fileName, isDirectory: false)
            guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
                  let fileSize = attrs[.size] as? NSNumber,
                  fileSize.intValue >= Self.minimumWAVByteCount
            else {
                continue
            }
            presentCount += 1
        }

        if presentCount == catalog.phrases.count {
            return .ready
        }
        if presentCount == 0 {
            return .stale(.corrupted)
        }
        return .partial(done: presentCount, total: catalog.phrases.count)
    }

    public func commitStagingDirectory(_ stagingURL: URL, manifest: PresetCacheManifest) throws {
        let fm = FileManager.default
        let stagingManifestURL = stagingURL.appendingPathComponent("manifest.json", isDirectory: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: stagingManifestURL, options: .atomic)

        try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)

        if fm.fileExists(atPath: activeURL.path) {
            _ = try fm.replaceItemAt(activeURL, withItemAt: stagingURL)
        } else {
            try fm.moveItem(at: stagingURL, to: activeURL)
        }

        preloadedChunks.removeAll()
        loadedIdentity = nil
        loadedManifest = nil
    }

    @discardableResult
    public func preload(expected: PresetCacheIdentity?) -> Int {
        guard status(for: expected) == .ready, let expected else {
            invalidateMemoryCache()
            return 0
        }
        if loadedIdentity == expected && preloadedChunks.count == catalog.phrases.count {
            return preloadedChunks.count
        }
        guard let manifest = readActiveManifest() else {
            invalidateMemoryCache()
            return 0
        }

        var decoded: [String: AudioChunk] = [:]
        decoded.reserveCapacity(catalog.phrases.count)

        for phrase in catalog.phrases {
            guard let entry = manifest.entries[phrase.id],
                  Self.isSafeFileName(entry.fileName)
            else {
                invalidateMemoryCache()
                return 0
            }
            let fileURL = activeURL.appendingPathComponent(entry.fileName, isDirectory: false)
            guard let data = try? Data(contentsOf: fileURL),
                  let chunk = try? WAVCodec.decodePCM16MonoWAV(data),
                  chunk.sampleRate == Self.targetSampleRate,
                  !chunk.samples.isEmpty
            else {
                invalidateMemoryCache()
                return 0
            }
            decoded[phrase.id] = chunk
        }

        preloadedChunks = decoded
        loadedIdentity = expected
        loadedManifest = manifest
        return preloadedChunks.count
    }

    public func invalidateMemoryCache() {
        preloadedChunks.removeAll()
        loadedIdentity = nil
        loadedManifest = nil
    }

    public func preloadedCount() -> Int {
        preloadedChunks.count
    }

    public func preloadedAudio(forPhraseID id: String) -> AudioChunk? {
        preloadedChunks[id]
    }

    /// O(1) 内存热路径校验：仅当已预加载的三元组与期望一致且全量短句已在内存时返回 `true`，避免高频磁盘 `stat`。
    public func isPreloadedReady(for expected: PresetCacheIdentity?) -> Bool {
        guard let expected else { return false }
        return loadedIdentity == expected && preloadedChunks.count == catalog.phrases.count
    }

    /// O(1) 内存热路径读取：三元组不匹配或未全量预加载时直接返回 `nil`（零磁盘 syscall）。
    public func preloadedAudioIfReady(forPhraseID id: String, expected: PresetCacheIdentity?) -> AudioChunk? {
        guard isPreloadedReady(for: expected) else { return nil }
        return preloadedChunks[id]
    }

    public func audioFileURL(forPhraseID id: String, expected: PresetCacheIdentity?) -> URL? {
        guard status(for: expected) == .ready,
              let manifest = readActiveManifest(),
              let entry = manifest.entries[id],
              Self.isSafeFileName(entry.fileName)
        else {
            return nil
        }
        return activeURL.appendingPathComponent(entry.fileName, isDirectory: false)
    }

    public func duration(forPhraseID id: String) -> TimeInterval? {
        if let loaded = loadedManifest?.entries[id]?.durationSeconds {
            return loaded
        }
        return readActiveManifest()?.entries[id]?.durationSeconds
    }

    public func hasReadyPhrase(in category: String, expected: PresetCacheIdentity?) -> Bool {
        guard status(for: expected) == .ready else { return false }
        let candidates = catalog.phrases(in: category)
        return candidates.contains { preloadedChunks[$0.id] != nil }
    }

    public func selectPhrase(
        in category: String,
        requirePreloadedAudio: Bool,
        randomIndex: (@Sendable (Int) -> Int)? = nil
    ) -> (phrase: PresetPhrase, audio: AudioChunk?)? {
        let allCandidates = catalog.phrases(in: category)
        let eligible: [PresetPhrase]
        if requirePreloadedAudio {
            eligible = allCandidates.filter { preloadedChunks[$0.id] != nil }
        } else {
            eligible = allCandidates
        }
        guard !eligible.isEmpty else { return nil }

        let pool: [PresetPhrase]
        if eligible.count >= 2, let lastID = lastSelectedIDByCategory[category] {
            let filtered = eligible.filter { $0.id != lastID }
            pool = filtered.isEmpty ? eligible : filtered
        } else {
            pool = eligible
        }

        let rawIndex = randomIndex?(pool.count) ?? Int.random(in: 0..<pool.count)
        let index = ((rawIndex % pool.count) + pool.count) % pool.count
        let chosen = pool[index]
        lastSelectedIDByCategory[category] = chosen.id
        return (phrase: chosen, audio: preloadedChunks[chosen.id])
    }

    private func readActiveManifest() -> PresetCacheManifest? {
        guard let data = try? Data(contentsOf: manifestURL) else { return nil }
        return try? JSONDecoder().decode(PresetCacheManifest.self, from: data)
    }

    private static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty,
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains("..")
        else {
            return false
        }
        return true
    }
}
