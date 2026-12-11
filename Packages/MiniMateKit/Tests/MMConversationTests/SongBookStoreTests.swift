import Foundation
import Testing
@testable import MMAudio
@testable import MMCore
@testable import MMConversation

@Suite("011 歌本持久化存储（SongBookStore）")
struct SongBookStoreTests {
    enum StoreKind: String, CaseIterable {
        case file
        case inMemory
    }

    private func makeTempRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("minimate-songbook-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeSampleAudio(sampleCount: Int = 2_400) -> AudioChunk {
        let samples = (0..<sampleCount).map { idx in
            Int16((idx % 200) * 50)
        }
        return AudioChunk(samples: samples, sampleRate: 24_000)
    }

    private func makeRecord(
        id: UUID = UUID(),
        title: String = "窗边小风",
        createdAt: Date,
        lastPerformedAt: Date? = nil,
        audio: AudioChunk,
        sha256Override: String? = nil,
        audioFileName: String? = nil
    ) throws -> SongRecord {
        let wav = try WAVCodec.encodeWAV(audio)
        let hash = sha256Override ?? SongAudioHash.sha256Hex(of: wav)
        return SongRecord(
            id: id,
            title: title,
            lyrics: ["窗边微风轻轻吹", "午后茶香慢慢散", "今天烦恼先放下", "小瓜陪你看云朵"],
            introLine: "为你写了这首窗边小风",
            reasonLine: "想在午后陪你一起放松一下",
            themeSource: .preference,
            themeKey: "preference.window-breeze",
            songEmotion: .gentle,
            memoryReferences: [],
            createdAt: createdAt,
            firstPerformedAt: createdAt,
            lastPerformedAt: lastPerformedAt ?? createdAt,
            completedOnce: false,
            duration: audio.duration,
            audioFileName: audioFileName ?? "\(id.uuidString).wav",
            provenance: SongProvenance(
                promptVersion: TextLLMSongComposer.promptVersion,
                composerModel: "qwen3.8-flash",
                rendererRouteID: "volc-music-v5.0",
                voiceID: "xiaogua-v5",
                audioSHA256: hash,
                generatedAt: createdAt
            )
        )
    }

    @Test("SB-1~SB-6 共享行为：插入、排序、markPerformed、删除与校验", arguments: [StoreKind.file, StoreKind.inMemory])
    func sharedStoreBehavior(kind: StoreKind) throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store: any SongBookStore = switch kind {
        case .file: try FileSongBookStore(root: tempRoot)
        case .inMemory: InMemorySongBookStore()
        }

        let t1 = Date(timeIntervalSince1970: 1_776_000_000)
        let t2 = t1.addingTimeInterval(600)
        let t3 = t1.addingTimeInterval(1200)
        let audio = makeSampleAudio()

        let r1 = try makeRecord(title: "第一首", createdAt: t1, audio: audio)
        let r2 = try makeRecord(title: "第二首", createdAt: t2, audio: audio)

        #expect(try store.list().isEmpty)
        #expect(try store.mostRecent() == nil)

        try store.insert(r1, audio: audio)
        try store.insert(r2, audio: audio)

        // 排序：lastPerformedAt 降序
        let listed = try store.list()
        #expect(listed.map(\.id) == [r2.id, r1.id])
        #expect(try store.mostRecent()?.id == r2.id)
        #expect(try store.totalBytes() > 0)

        // audioURL
        let url1 = try store.audioURL(for: r1.id)
        #expect(url1.lastPathComponent == r1.audioFileName)

        // markPerformed 刷新排序与 completedOnce 单调置 true
        try store.markPerformed(r1.id, at: t3, completed: true)
        let afterMark = try store.list()
        #expect(afterMark.first?.id == r1.id)
        #expect(afterMark.first?.completedOnce == true)

        try store.markPerformed(r1.id, at: t3.addingTimeInterval(60), completed: false)
        #expect(try store.mostRecent()?.completedOnce == true)

        // 重复 ID 报错
        #expect(throws: SongBookError.duplicateID(r1.id)) {
            try store.insert(r1, audio: audio)
        }

        // SHA-256 不一致报错
        let badHashRecord = try makeRecord(title: "坏哈希", createdAt: t3, audio: audio, sha256Override: String(repeating: "0", count: 64))
        do {
            try store.insert(badHashRecord, audio: audio)
            Issue.record("预期抛出 hashMismatch")
        } catch SongBookError.hashMismatch {
            // expected
        }

        // 空音频报错
        let emptyAudio = AudioChunk(samples: [], sampleRate: 24_000)
        let emptyRecord = try makeRecord(title: "空音频", createdAt: t3, audio: audio)
        #expect(throws: SongBookError.emptyAudio) {
            try store.insert(emptyRecord, audio: emptyAudio)
        }

        // 非法文件名（路径穿越）报错
        let traversalRecord = try makeRecord(title: "非法路径", createdAt: t3, audio: audio, audioFileName: "../escape.wav")
        #expect(throws: SongBookError.invalidAudioFileName("../escape.wav")) {
            try store.insert(traversalRecord, audio: audio)
        }

        // 删除单首 & 删除全部
        try store.delete(r1.id)
        #expect(try store.list().map(\.id) == [r2.id])
        #expect(throws: SongBookError.notFound(r1.id)) {
            try store.audioURL(for: r1.id)
        }

        try store.deleteAll()
        #expect(try store.list().isEmpty)
    }

    @Test("SB-5 FileSongBookStore 重启持久化、缺失音频剔除、孤儿/staging 清理与损坏索引备份")
    func fileStorePersistenceAndStartupRepair() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let t1 = Date(timeIntervalSince1970: 1_776_000_000)
        let audio = makeSampleAudio()
        let keepRecord = try makeRecord(title: "保留歌曲", createdAt: t1, audio: audio)
        let dropRecord = try makeRecord(title: "音频丢失", createdAt: t1.addingTimeInterval(60), audio: audio)

        do {
            let store = try FileSongBookStore(root: root)
            try store.insert(keepRecord, audio: audio)
            try store.insert(dropRecord, audio: audio)
        }

        // 人为制造：删除 dropRecord 音频、添加孤儿音频与 staging 文件
        let fm = FileManager.default
        let audioDir = root.appendingPathComponent("audio", isDirectory: true)
        try fm.removeItem(at: audioDir.appendingPathComponent(dropRecord.audioFileName))
        let orphanFile = audioDir.appendingPathComponent("orphan-leftover.wav")
        let stagingAudio = audioDir.appendingPathComponent(".staging-abc.wav")
        let stagingIndex = root.appendingPathComponent(".staging-index-abc.json")
        try Data("orphan".utf8).write(to: orphanFile)
        try Data("staging".utf8).write(to: stagingAudio)
        try Data("staging".utf8).write(to: stagingIndex)

        // 重启恢复
        let reopened = try FileSongBookStore(root: root)
        #expect(try reopened.list().map(\.id) == [keepRecord.id])
        #expect(reopened.droppedMissingAudioCount == 1)
        #expect(!fm.fileExists(atPath: orphanFile.path))
        #expect(!fm.fileExists(atPath: stagingAudio.path))
        #expect(!fm.fileExists(atPath: stagingIndex.path))

        // 人为破坏 index.json -> 备份为 index.corrupt-*.json 并安全重置为空歌本
        let indexURL = root.appendingPathComponent("index.json")
        try Data("{corrupt-json".utf8).write(to: indexURL)

        let repaired = try FileSongBookStore(root: root)
        #expect(try repaired.list().isEmpty)
        #expect(repaired.corruptIndexBackupCount == 1)
        let rootFiles = try fm.contentsOfDirectory(atPath: root.path)
        #expect(rootFiles.contains { $0.hasPrefix("index.corrupt-") && $0.hasSuffix(".json") })
    }

    @Test("SB-9 FileSongBookStore 并发读写线程安全")
    func fileStoreConcurrentAccess() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try FileSongBookStore(root: root)
        let audio = makeSampleAudio(sampleCount: 480)
        let baseDate = Date(timeIntervalSince1970: 1_776_000_000)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 0..<8 {
                let record = try makeRecord(
                    title: "并发歌曲\(idx)",
                    createdAt: baseDate.addingTimeInterval(Double(idx)),
                    audio: audio
                )
                group.addTask {
                    try store.insert(record, audio: audio)
                    _ = try store.list()
                    try store.markPerformed(record.id, at: baseDate.addingTimeInterval(Double(idx + 100)), completed: true)
                    _ = try store.totalBytes()
                }
            }
            try await group.waitForAll()
        }

        let all = try store.list()
        #expect(all.count == 8)
        let allCompleted = all.allSatisfy(\.completedOnce)
        #expect(allCompleted)
    }
}
