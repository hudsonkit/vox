@preconcurrency import CoreML
import Foundation
import Testing
import VoxCore
@testable import HudsonSpeechEngine

@Suite("CoreMLPlacementCache")
struct CoreMLPlacementCacheTests {
    private static let verifiedPlacement = CoreMLPlacement(
        neuralEngineOperations: 420,
        cpuOperations: 18,
        gpuOperations: 0,
        unknownOperations: 0,
        neuralEngineComputeOperations: 120,
        cpuComputeOperations: 0,
        neuralEngineEstimatedCost: 0.96,
        cpuEstimatedCost: 0.04
    )

    private static let unverifiedPlacement = CoreMLPlacement(
        neuralEngineOperations: 0,
        cpuOperations: 420,
        gpuOperations: 0,
        unknownOperations: 0,
        neuralEngineComputeOperations: 0,
        cpuComputeOperations: 120,
        neuralEngineEstimatedCost: 0.0,
        cpuEstimatedCost: 1.0
    )

    @Test("Verified placement round-trips and unverified placement is never cached")
    func verifiedRoundTripAndUnverifiedSkipped() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vox-placement-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let modelDir = root.appendingPathComponent("Encoder.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try Data("encoder-weights".utf8).write(to: modelDir.appendingPathComponent("coremldata.bin"))

        let cache = CoreMLPlacementCache(
            directory: root.appendingPathComponent("cache", isDirectory: true),
            osVersion: "Version 15.5 (Build 24F74)"
        )

        #expect(cache.read(url: modelDir, modelId: "parakeet:v3", computeUnits: .cpuAndNeuralEngine) == nil)

        cache.write(Self.unverifiedPlacement, url: modelDir, modelId: "parakeet:v3", computeUnits: .cpuAndNeuralEngine)
        #expect(cache.read(url: modelDir, modelId: "parakeet:v3", computeUnits: .cpuAndNeuralEngine) == nil)

        cache.write(Self.verifiedPlacement, url: modelDir, modelId: "parakeet:v3", computeUnits: .cpuAndNeuralEngine)
        let hit = cache.read(url: modelDir, modelId: "parakeet:v3", computeUnits: .cpuAndNeuralEngine)
        #expect(hit == Self.verifiedPlacement)
    }

    @Test("Cache invalidates when OS build, compute units, artifact size, or mtime changes")
    func invalidatesOnKeyChanges() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vox-placement-invalidation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let modelDir = root.appendingPathComponent("Encoder.mlmodelc", isDirectory: true)
        let dataFile = modelDir.appendingPathComponent("coremldata.bin")
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: dataFile)
        let originalDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: dataFile.path)

        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let cache = CoreMLPlacementCache(directory: cacheDir, osVersion: "Build-A")
        cache.write(Self.verifiedPlacement, url: modelDir, modelId: "parakeet:v3", computeUnits: .cpuAndNeuralEngine)
        #expect(cache.read(url: modelDir, modelId: "parakeet:v3", computeUnits: .cpuAndNeuralEngine) == Self.verifiedPlacement)

        // Different OS version -> miss.
        let upgradedOSCache = CoreMLPlacementCache(directory: cacheDir, osVersion: "Build-B")
        #expect(upgradedOSCache.read(url: modelDir, modelId: "parakeet:v3", computeUnits: .cpuAndNeuralEngine) == nil)

        // Different compute units -> miss.
        #expect(cache.read(url: modelDir, modelId: "parakeet:v3", computeUnits: .all) == nil)

        // Different mtime -> miss.
        try FileManager.default.setAttributes(
            [.modificationDate: originalDate.addingTimeInterval(60)],
            ofItemAtPath: dataFile.path
        )
        #expect(cache.read(url: modelDir, modelId: "parakeet:v3", computeUnits: .cpuAndNeuralEngine) == nil)

        // Restore mtime, change size -> miss.
        try Data("v2-longer-artifact".utf8).write(to: dataFile)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: dataFile.path)
        #expect(cache.read(url: modelDir, modelId: "parakeet:v3", computeUnits: .cpuAndNeuralEngine) == nil)
    }
}
