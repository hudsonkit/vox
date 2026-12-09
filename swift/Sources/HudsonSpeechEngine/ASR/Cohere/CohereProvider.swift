import CoreML
import Foundation
import VoxCore

struct CohereModelManifest: Sendable, Equatable {
    let modelId: String
    let name: String
    let backend: String
    let repositoryFolderName: String
    let revision: String
    let variantPrefix: String
    let cacheDirectoryName: String
    let requiredModelDirectories: [String]
    let requiredMetadataFiles: [String]
    let pipelineModel: CohereAsrConfig.Model

    static let transcribe2Nano = CohereModelManifest(
        modelId: "cohere:transcribe-2-nano",
        name: "Cohere Transcribe 2.0 Nano",
        backend: "cohere",
        repositoryFolderName: "FluidInference/cohere-transcribe-2.0-nano-coreml",
        revision: "main",
        variantPrefix: "q8",
        cacheDirectoryName: "cohere-transcribe-2.0-nano",
        requiredModelDirectories: [
            "cohere_encoder_v2.mlmodelc",
            "cohere_decoder_cache_external_v3.mlmodelc",
            "cohere_alignment_head.mlmodelc",
        ],
        requiredMetadataFiles: [
            "vocab.json",
            "alignment_tokenizer.json",
        ],
        pipelineModel: .transcribe2Nano
    )

    static let builtin: [CohereModelManifest] = [.transcribe2Nano]
}

protocol CohereModelArtifactDownloader: Sendable {
    func download(
        manifest: CohereModelManifest,
        to modelsRootDirectory: URL,
        progress: @escaping @Sendable (ModelProgress) -> Void
    ) async throws
}

struct CohereModelStore: Sendable {
    let manifest: CohereModelManifest
    private let downloader: any CohereModelArtifactDownloader
    private let preferredModelsRootOverride: URL?

    init(
        manifest: CohereModelManifest = .transcribe2Nano,
        downloader: any CohereModelArtifactDownloader = VoxCohereArtifactDownloader(),
        preferredModelsRootDirectory: URL? = nil
    ) {
        self.manifest = manifest
        self.downloader = downloader
        self.preferredModelsRootOverride = preferredModelsRootDirectory
    }

    func preferredModelsRootDirectory() -> URL {
        if let preferredModelsRootOverride {
            return preferredModelsRootOverride
        }
        return RuntimePaths.voxHomeURL()
            .appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
    }

    func preferredInstallDirectory() -> URL {
        preferredModelsRootDirectory()
            .appendingPathComponent(manifest.cacheDirectoryName, isDirectory: true)
            .appendingPathComponent(manifest.variantPrefix, isDirectory: true)
    }

    func isInstalled(fileManager: FileManager = .default) -> Bool {
        installedDirectory(fileManager: fileManager) != nil
    }

    func installedDirectory(fileManager: FileManager = .default) -> URL? {
        let dir = preferredInstallDirectory()
        return hasRequiredArtifacts(at: dir, fileManager: fileManager) ? dir : nil
    }

    func ensureInstalled(
        fileManager: FileManager = .default,
        progress: @escaping @Sendable (ModelProgress) -> Void
    ) async throws -> URL {
        if let installed = installedDirectory(fileManager: fileManager) {
            progress(ModelProgress(modelId: manifest.modelId, progress: 0.8, status: "installed"))
            return installed
        }

        let modelsRoot = preferredModelsRootDirectory()
        try fileManager.createDirectory(at: modelsRoot, withIntermediateDirectories: true)

        progress(ModelProgress(modelId: manifest.modelId, progress: 0.05, status: "starting"))
        try await downloader.download(manifest: manifest, to: modelsRoot, progress: progress)

        if let installed = installedDirectory(fileManager: fileManager) {
            progress(ModelProgress(modelId: manifest.modelId, progress: 0.8, status: "installed"))
            return installed
        }

        throw NSError(domain: "VoxEngine", code: 204, userInfo: [
            NSLocalizedDescriptionKey:
                "Cohere Transcribe model download completed, but the expected CoreML artifacts were not found."
        ])
    }

    private func hasRequiredArtifacts(at directory: URL, fileManager: FileManager) -> Bool {
        guard fileManager.fileExists(atPath: directory.path) else {
            return false
        }
        let modelsPresent = manifest.requiredModelDirectories.allSatisfy { dirName in
            let modelDir = directory.appendingPathComponent(dirName)
            return fileManager.fileExists(atPath: modelDir.path)
                && fileManager.fileExists(atPath: modelDir.appendingPathComponent("coremldata.bin").path)
        }
        guard modelsPresent else { return false }

        return manifest.requiredMetadataFiles.allSatisfy { fileName in
            fileManager.fileExists(atPath: directory.appendingPathComponent(fileName).path)
        }
    }
}

struct VoxCohereArtifactDownloader: CohereModelArtifactDownloader {
    private let log = VoxLog.engine

    func download(
        manifest: CohereModelManifest,
        to modelsRootDirectory: URL,
        progress: @escaping @Sendable (ModelProgress) -> Void
    ) async throws {
        log.info("Downloading \(manifest.cacheDirectoryName) (\(manifest.variantPrefix)) from \(manifest.repositoryFolderName)")

        let repoInstallRoot = modelsRootDirectory.appendingPathComponent(
            manifest.cacheDirectoryName,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: repoInstallRoot, withIntermediateDirectories: true)

        let prefix = manifest.variantPrefix
        let requiredDirPrefixes = manifest.requiredModelDirectories.map { "\(prefix)/\($0)/" }
        let requiredFiles = Set(manifest.requiredMetadataFiles.map { "\(prefix)/\($0)" })
        var filesToDownload: [(path: String, size: Int)] = []

        func shouldProcessDirectory(_ itemPath: String) -> Bool {
            itemPath == prefix || requiredDirPrefixes.contains { req in
                itemPath == String(req.dropLast())
                    || itemPath.hasPrefix(req)
                    || req.hasPrefix(itemPath + "/")
            }
        }

        func shouldIncludeFile(_ itemPath: String) -> Bool {
            requiredFiles.contains(itemPath)
                || requiredDirPrefixes.contains { itemPath.hasPrefix($0) }
        }

        func listDirectory(path: String) async throws {
            let items = try await VoxModelHub.listDirectory(
                repoPath: manifest.repositoryFolderName,
                path: path,
                revision: manifest.revision
            )
            for item in items {
                guard let itemPath = item["path"] as? String,
                      let itemType = item["type"] as? String else {
                    continue
                }
                if itemType == "directory" {
                    if shouldProcessDirectory(itemPath) {
                        try await listDirectory(path: itemPath)
                    }
                } else if itemType == "file", shouldIncludeFile(itemPath) {
                    let size = item["size"] as? Int ?? 0
                    filesToDownload.append((path: itemPath, size: max(0, size)))
                }
            }
        }

        progress(ModelProgress(modelId: manifest.modelId, progress: 0.1, status: "listing"))
        try await listDirectory(path: prefix)
        filesToDownload.sort { $0.path < $1.path }

        let totalBytes = filesToDownload.reduce(0) { $0 + $1.size }
        var downloadedBytes = 0

        for (index, file) in filesToDownload.enumerated() {
            let destinationURL = repoInstallRoot.appendingPathComponent(file.path)
            try await VoxModelHub.downloadFile(
                repoPath: manifest.repositoryFolderName,
                remotePath: file.path,
                to: destinationURL,
                revision: manifest.revision
            )
            downloadedBytes += file.size

            let fraction: Double = if totalBytes > 0 {
                Double(downloadedBytes) / Double(totalBytes)
            } else if !filesToDownload.isEmpty {
                Double(index + 1) / Double(filesToDownload.count)
            } else {
                1.0
            }
            let scaledProgress = min(max((fraction * 0.7) + 0.1, 0.1), 0.8)
            progress(
                ModelProgress(
                    modelId: manifest.modelId,
                    progress: scaledProgress,
                    status: "downloading \(index + 1)/\(filesToDownload.count)"
                )
            )
        }

        log.info("Downloaded all required artifacts for \(manifest.cacheDirectoryName)")
    }
}

actor CohereModelSession {
    struct LoadedBackend: Sendable {
        let transcribe: @Sendable ([Float], CohereAsrConfig.Language?, CohereAsrConfig.TranscriptMode) async throws -> CoherePipeline.TranscriptionResult
    }

    private struct LoadFlight {
        let id: UUID
        let task: Task<LoadedBackend, Error>
        var progress: ModelProgress
        var observers: [@Sendable (ModelProgress) -> Void]
    }

    let manifest: CohereModelManifest
    let store: CohereModelStore
    private let residency: NativeASRResidency?
    private let loadBackend: @Sendable (@escaping @Sendable (ModelProgress) -> Void) async throws -> LoadedBackend
    private var loaded: LoadedBackend?
    private var loadFlight: LoadFlight?

    init(
        manifest: CohereModelManifest,
        store: CohereModelStore,
        wordTimestamps: Bool,
        residency: NativeASRResidency? = .shared
    ) {
        self.manifest = manifest
        self.store = store
        self.residency = residency
        let pipeline = CoherePipeline()
        self.loadBackend = { progress in
            let directory = try await store.ensureInstalled(progress: progress)
            progress(ModelProgress(modelId: manifest.modelId, progress: 0.85, status: "loading"))
            let models = try await ASRLoadStage(
                modelId: manifest.modelId,
                component: "cohere-models",
                phase: "model-load"
            ).measureAsync {
                try await CoherePipeline.loadModels(
                    encoderDir: directory,
                    decoderDir: directory,
                    vocabDir: directory,
                    model: manifest.pipelineModel,
                    decoderVariant: .v3,
                    encoderComputeUnits: .cpuAndNeuralEngine,
                    decoderComputeUnits: .cpuAndNeuralEngine,
                    wordTimestamps: wordTimestamps
                )
            }
            return LoadedBackend { samples, language, transcriptMode in
                try await pipeline.transcribeLong(
                    audio: samples,
                    models: models,
                    language: language,
                    transcriptMode: transcriptMode,
                    skipSilentWindows: samples.count > CohereAsrConfig.maxSamples
                )
            }
        }
    }

    /// Test seam for exercising single-flight loading and `NativeASRResidency` eviction without Core ML artifacts.
    init(
        manifest: CohereModelManifest = .transcribe2Nano,
        store: CohereModelStore = CohereModelStore(),
        residency: NativeASRResidency? = .shared,
        loadBackend: @escaping @Sendable (@escaping @Sendable (ModelProgress) -> Void) async throws -> LoadedBackend
    ) {
        self.manifest = manifest
        self.store = store
        self.residency = residency
        self.loadBackend = loadBackend
    }

    func isPreloaded() -> Bool {
        loaded != nil
    }

    func evict() {
        loaded = nil
    }

    func ensureLoaded(progress: @escaping @Sendable (ModelProgress) -> Void) async throws -> LoadedBackend {
        if let loaded {
            progress(ModelProgress(modelId: manifest.modelId, progress: 1.0, status: "ready"))
            return loaded
        }

        let task: Task<LoadedBackend, Error>
        if var flight = loadFlight {
            flight.observers.append(progress)
            loadFlight = flight
            progress(flight.progress)
            task = flight.task
        } else {
            let id = UUID()
            task = Task { try await self.initialize(flightID: id) }
            loadFlight = LoadFlight(
                id: id,
                task: task,
                progress: ModelProgress(modelId: manifest.modelId, progress: 0.05, status: "starting"),
                observers: [progress]
            )
        }
        return try await task.value
    }

    private func initialize(flightID: UUID) async throws -> LoadedBackend {
        var lease: UUID?
        do {
            if let residency {
                lease = try await residency.acquire(modelId: manifest.modelId, unload: { [weak self] in
                    await self?.evict()
                })
            }
            let backend = try await loadBackend { [weak self] update in
                Task { await self?.publishProgress(update, flightID: flightID) }
            }
            loaded = backend
            publishProgress(ModelProgress(modelId: manifest.modelId, progress: 1.0, status: "ready"), flightID: flightID)
            if let lease, let residency { await residency.release(lease) }
            loadFlight = nil
            return backend
        } catch {
            if let lease, let residency { await residency.release(lease) }
            loadFlight = nil
            throw error
        }
    }

    private func publishProgress(_ update: ModelProgress, flightID: UUID) {
        guard var flight = loadFlight, flight.id == flightID else { return }
        flight.progress = update
        loadFlight = flight
        for observer in flight.observers {
            observer(update)
        }
    }

    func transcribe(
        samples: [Float],
        language: CohereAsrConfig.Language?,
        transcriptMode: CohereAsrConfig.TranscriptMode
    ) async throws -> CoherePipeline.TranscriptionResult {
        let backend = try await ensureLoaded { _ in }
        var lease: UUID?
        do {
            if let residency {
                lease = try await residency.acquire(modelId: manifest.modelId, unload: { [weak self] in
                    await self?.evict()
                })
            }
            let result = try await backend.transcribe(samples, language, transcriptMode)
            if let lease, let residency { await residency.release(lease) }
            return result
        } catch {
            if let lease, let residency { await residency.release(lease) }
            throw error
        }
    }
}

public final class CohereProvider: @unchecked Sendable, ASRProvider {
    public static let fallbackModelIDs = ["cohere:transcribe-2-nano"]

    private let log = VoxLog.engine
    private let manifests: [CohereModelManifest]
    private let audioLoader: ParakeetAudioLoader
    private let env: [String: String]?
    private let modelsRootOverride: URL?
    private var sessions: [String: CohereModelSession] = [:]
    private let sessionLock = NSLock()

    public init(
        env: [String: String]? = nil,
        modelsRootDirectory: URL? = nil
    ) {
        self.manifests = CohereModelManifest.builtin
        self.audioLoader = ParakeetAudioLoader()
        self.env = env
        self.modelsRootOverride = modelsRootDirectory
    }

    public func models() async -> [ASRModelInfo] {
        var infos: [ASRModelInfo] = []
        for manifest in manifests {
            let session = session(for: manifest)
            infos.append(await modelInfo(for: session))
        }
        return infos
    }

    public func install(
        modelId: String,
        progress: @escaping @Sendable (ModelProgress) -> Void
    ) async throws -> ASRModelInfo {
        let session = try resolveSession(modelId: modelId)
        _ = try await session.ensureLoaded(progress: progress)
        log.info("\(session.manifest.name) loaded")
        return await modelInfo(for: session)
    }

    public func preload(
        modelId: String,
        progress: @escaping @Sendable (ModelProgress) -> Void
    ) async throws -> ASRModelInfo {
        let session = try resolveSession(modelId: modelId)
        _ = try await session.ensureLoaded(progress: progress)
        log.info("\(session.manifest.name) loaded")
        return await modelInfo(for: session)
    }

    public func transcribe(url: URL, modelId: String) async throws -> TranscriptionOutput {
        let trace = TranscriptionTrace()
        let session = try resolveSession(modelId: modelId)

        trace.begin("file_check")
        try validateAudioFile(url: url)
        let inputBytes = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue) ?? 0
        trace.end("\(inputBytes) bytes")

        trace.begin("model_check")
        let wasPreloaded = await session.isPreloaded()
        trace.end(wasPreloaded ? "already loaded" : "needs load")

        if !wasPreloaded {
            trace.begin("model_load")
        }
        _ = try await session.ensureLoaded { _ in }
        if !wasPreloaded {
            trace.end("initialized")
        }

        trace.begin("audio_load")
        let loadedInput = try audioLoader.load(from: url)
        _ = trace.end("\(loadedInput.samples.count) samples")

        trace.begin("audio_prepare")
        let preparedSamples = prepareSamples(loadedInput.samples)
        trace.end(preparedSamples.count == loadedInput.samples.count ? "unchanged" : "padded")

        trace.begin("inference")
        let result = try await session.transcribe(
            samples: preparedSamples,
            language: resolvedLanguage(),
            transcriptMode: resolvedTranscriptMode()
        )
        let inferenceMs = trace.end("\(result.text.count) chars")

        let words = mapWordTimings(result)
        let metrics = TranscriptionMetrics(
            traceId: trace.traceId,
            audioDurationMs: loadedInput.audioDurationMs,
            inputBytes: loadedInput.inputBytes,
            wasPreloaded: wasPreloaded,
            fileCheckMs: trace.durationMs(for: "file_check"),
            modelCheckMs: trace.durationMs(for: "model_check"),
            modelLoadMs: trace.durationMs(for: "model_load"),
            audioLoadMs: loadedInput.audioLoadMs,
            audioPrepareMs: trace.durationMs(for: "audio_prepare"),
            inferenceMs: inferenceMs,
            totalMs: trace.elapsedMs
        )

        log.info("Cohere trace complete \(trace.summary)")
        return TranscriptionOutput(
            modelId: session.manifest.modelId,
            text: result.text.trimmingCharacters(in: .whitespacesAndNewlines),
            elapsedMs: metrics.totalMs,
            metrics: metrics,
            words: words
        )
    }

    private func resolveSession(modelId: String) throws -> CohereModelSession {
        guard let manifest = manifests.first(where: { $0.modelId == modelId }) else {
            throw NSError(domain: "VoxEngine", code: 201, userInfo: [
                NSLocalizedDescriptionKey: "Unsupported Cohere Transcribe model: \(modelId)"
            ])
        }
        return session(for: manifest)
    }

    private func session(for manifest: CohereModelManifest) -> CohereModelSession {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        if let existing = sessions[manifest.modelId] {
            return existing
        }
        let store = CohereModelStore(
            manifest: manifest,
            preferredModelsRootDirectory: modelsRootOverride
        )
        let created = CohereModelSession(
            manifest: manifest,
            store: store,
            wordTimestamps: resolvedWordTimestampsEnabled()
        )
        sessions[manifest.modelId] = created
        return created
    }

    private func modelInfo(for session: CohereModelSession) async -> ASRModelInfo {
        ASRModelInfo(
            id: session.manifest.modelId,
            name: session.manifest.name,
            backend: session.manifest.backend,
            installed: session.store.isInstalled(),
            preloaded: await session.isPreloaded(),
            available: true
        )
    }

    private func envValue(_ key: String) -> String? {
        let raw = env?[key] ?? ProcessInfo.processInfo.environment[key]
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    private func resolvedLanguage() -> CohereAsrConfig.Language? {
        guard let raw = envValue("VOX_COHERE_LANGUAGE")?.lowercased(), raw != "auto" else {
            return nil
        }
        return CohereAsrConfig.Language(rawValue: raw)
    }

    private func resolvedTranscriptMode() -> CohereAsrConfig.TranscriptMode {
        if let raw = envValue("VOX_COHERE_TRANSCRIPT_MODE")?.lowercased(),
           let mode = CohereAsrConfig.TranscriptMode(rawValue: raw) {
            return mode
        }
        return .clean
    }

    private func resolvedWordTimestampsEnabled() -> Bool {
        guard let raw = envValue("VOX_COHERE_WORD_TIMESTAMPS")?.lowercased() else {
            return true
        }
        return !["0", "false", "no", "off"].contains(raw)
    }

    private func prepareSamples(_ samples: [Float]) -> [Float] {
        // Ensure at least 0.25 s (4,000 samples @ 16 kHz) so the STFT produces valid frames.
        let minimumSamples = 4_000
        guard samples.count < minimumSamples else { return samples }
        return samples + Array(repeating: 0, count: minimumSamples - samples.count)
    }

    private func mapWordTimings(_ result: CoherePipeline.TranscriptionResult) -> [VoxCore.WordTiming] {
        guard let timings = result.wordTimings, !timings.isEmpty else {
            return []
        }
        let confidences = result.tokenTimings?.map(\.confidence) ?? []
        return timings.enumerated().map { index, timing in
            let confidence = index < confidences.count ? confidences[index] : 1.0
            return VoxCore.WordTiming(
                word: timing.word,
                start: timing.startTime,
                end: timing.endTime,
                confidence: confidence
            )
        }
    }

    private func validateAudioFile(url: URL) throws {
        let path = url.path
        guard FileManager.default.fileExists(atPath: path) else {
            throw NSError(domain: "VoxEngine", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "Audio file not found at \(path)"
            ])
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw NSError(domain: "VoxEngine", code: 7, userInfo: [
                NSLocalizedDescriptionKey: "Expected an audio file but found a directory at \(path)"
            ])
        }

        guard FileManager.default.isReadableFile(atPath: path) else {
            throw NSError(domain: "VoxEngine", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "Audio file is not readable at \(path)"
            ])
        }
    }
}
