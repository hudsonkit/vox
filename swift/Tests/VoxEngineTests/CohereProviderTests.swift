import Foundation
import Testing
import VoxCore
@testable import HudsonSpeechEngine

@Suite("CohereProvider")
struct CohereProviderTests {
    @Test("ProviderRegistry resolves cohere builtin and advertises cohere:transcribe-2-nano")
    func registryListsCohereNano() async {
        let registry = ProviderRegistry(
            config: ProvidersConfig(providers: [
                ProviderEntry(id: "parakeet", kind: .asr, builtin: true),
                ProviderEntry(id: "cohere", kind: .asr, builtin: true),
            ])
        )
        let models = await registry.models()
        #expect(models.contains(where: { $0.id == "parakeet:v3" }))
        #expect(models.contains(where: { $0.id == "cohere:transcribe-2-nano" && $0.backend == "cohere" }))
    }

    @Test("ModelCatalogStore includes Cohere Transcribe 2.0 Nano CoreML and MLX entries")
    func catalogIncludesCohere2Nano() {
        let catalog = ModelCatalogStore.loadBundledCatalog()
        #expect(catalog.models.contains(where: { $0.id == "cohere:transcribe-2-nano" && $0.family == SpeechModelFamily.cohereTranscribe }))
        #expect(catalog.models.contains(where: { $0.id == "mlx-community/cohere-transcribe-2.0-nano-8bit" && $0.family == SpeechModelFamily.mlxAudio }))
    }

    @Test("CohereModelStore detects required q8 artifacts")
    func storeDetectsInstalledArtifacts() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("vox-cohere-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = CohereModelStore(manifest: .transcribe2Nano, preferredModelsRootDirectory: tempRoot)
        #expect(!store.isInstalled())

        let q8 = store.preferredInstallDirectory()
        for dir in CohereModelManifest.transcribe2Nano.requiredModelDirectories {
            let modelDir = q8.appendingPathComponent(dir, isDirectory: true)
            try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
            try Data("ok".utf8).write(to: modelDir.appendingPathComponent("coremldata.bin"))
        }
        for file in CohereModelManifest.transcribe2Nano.requiredMetadataFiles {
            try Data("{}".utf8).write(to: q8.appendingPathComponent(file))
        }

        #expect(store.isInstalled())
        #expect(store.installedDirectory() == q8)
    }

    @Test("CohereModelSession deduplicates concurrent loads into one flight")
    func sessionDeduplicatesConcurrentLoads() async throws {
        let gate = LoadGate()
        let residency = NativeASRResidency()
        let session = CohereModelSession(residency: residency) { progress in
            progress(ModelProgress(modelId: "cohere:transcribe-2-nano", progress: 0.5, status: "loading"))
            await gate.wait()
            return CohereModelSession.LoadedBackend { _, _, _ in
                CoherePipeline.TranscriptionResult(
                    text: "ok",
                    tokenIds: [],
                    encoderSeconds: 0,
                    decoderSeconds: 0,
                    totalSeconds: 0,
                    cappedWindows: 0
                )
            }
        }

        let first = Task { try await session.ensureLoaded { _ in } }
        await gate.waitUntilEntered()
        let second = Task { try await session.ensureLoaded { _ in } }
        await Task.yield()
        await gate.release()

        _ = try await first.value
        _ = try await second.value
        #expect(await gate.loadCount == 1)
        #expect(await session.isPreloaded())
    }

    @Test("CohereModelSession coordinates eviction through NativeASRResidency")
    func sessionParticipatesInResidencyEviction() async throws {
        let residency = NativeASRResidency()
        let parakeetEvictions = EvictionCounter()

        let parakeetLease = try await residency.acquire(modelId: "parakeet:v3") {
            await parakeetEvictions.record()
        }
        await residency.release(parakeetLease)

        let session = CohereModelSession(residency: residency) { _ in
            CohereModelSession.LoadedBackend { _, _, _ in
                CoherePipeline.TranscriptionResult(
                    text: "cohere",
                    tokenIds: [],
                    encoderSeconds: 0,
                    decoderSeconds: 0,
                    totalSeconds: 0,
                    cappedWindows: 0
                )
            }
        }

        _ = try await session.ensureLoaded { _ in }
        #expect(await parakeetEvictions.count == 1)
        #expect(await session.isPreloaded())

        // Switching back to another native ASR model evicts Cohere.
        let nextLease = try await residency.acquire(modelId: "parakeet:v3") {}
        await residency.release(nextLease)
        #expect(await session.isPreloaded() == false)
    }
}

private actor LoadGate {
    private(set) var loadCount = 0
    private var entered = false
    private var released = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        loadCount += 1
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        if !released {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
    }

    func waitUntilEntered() async {
        if !entered {
            await withCheckedContinuation { enteredWaiter = $0 }
        }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters = []
        waiters.forEach { $0.resume() }
    }
}

private actor EvictionCounter {
    private(set) var count = 0
    func record() { count += 1 }
}
