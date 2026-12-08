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
}
