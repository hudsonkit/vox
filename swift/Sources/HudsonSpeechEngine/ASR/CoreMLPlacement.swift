@preconcurrency import CoreML
import CryptoKit
import Foundation
import VoxCore

/// Persists verified encoder ANE placements per (model artifact, OS build, compute units)
/// so warm launches and reloads skip redundant `MLComputePlan.load` graph passes.
struct CoreMLPlacementCache: Sendable {
  struct Key: Codable, Equatable, Sendable {
    let modelId: String
    let osVersion: String
    let computeUnits: Int
    let artifactSize: Int64
    let artifactMtimeNanos: Int64
  }

  private struct Entry: Codable, Sendable {
    let key: Key
    let placement: CoreMLPlacement
  }

  let directory: URL
  let osVersion: String

  static let shared = CoreMLPlacementCache(
    directory: RuntimePaths.voxHomeURL()
      .appendingPathComponent("cache", isDirectory: true)
      .appendingPathComponent("placement", isDirectory: true),
    osVersion: ProcessInfo.processInfo.operatingSystemVersionString
  )

  init(directory: URL, osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString) {
    self.directory = directory
    self.osVersion = osVersion
  }

  func makeKey(url: URL, modelId: String, computeUnits: MLComputeUnits) -> Key? {
    let probeURL: URL = {
      let coremlData = url.appendingPathComponent("coremldata.bin")
      if FileManager.default.fileExists(atPath: coremlData.path) { return coremlData }
      let mil = url.appendingPathComponent("model.mil")
      if FileManager.default.fileExists(atPath: mil.path) { return mil }
      return url
    }()
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: probeURL.path),
          let size = (attrs[.size] as? NSNumber)?.int64Value,
          let mtime = attrs[.modificationDate] as? Date
    else {
      return nil
    }
    return Key(
      modelId: modelId,
      osVersion: osVersion,
      computeUnits: computeUnits.rawValue,
      artifactSize: size,
      artifactMtimeNanos: Int64((mtime.timeIntervalSince1970 * 1_000_000_000).rounded())
    )
  }

  func read(url: URL, modelId: String, computeUnits: MLComputeUnits) -> CoreMLPlacement? {
    guard let key = makeKey(url: url, modelId: modelId, computeUnits: computeUnits) else { return nil }
    let file = cacheFileURL(for: key)
    guard let data = try? Data(contentsOf: file),
          let entry = try? JSONDecoder().decode(Entry.self, from: data),
          entry.key == key,
          entry.placement.verified
    else {
      return nil
    }
    return entry.placement
  }

  func write(_ placement: CoreMLPlacement, url: URL, modelId: String, computeUnits: MLComputeUnits) {
    guard placement.verified,
          let key = makeKey(url: url, modelId: modelId, computeUnits: computeUnits)
    else {
      return
    }
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let data = try JSONEncoder().encode(Entry(key: key, placement: placement))
      try data.write(to: cacheFileURL(for: key), options: .atomic)
    } catch {
      VoxLog.engine.debug("CoreML placement cache write skipped model=\(modelId): \(error.localizedDescription)")
    }
  }

  private func cacheFileURL(for key: Key) -> URL {
    let raw = "\(key.modelId)|\(key.osVersion)|\(key.computeUnits)|\(key.artifactSize)|\(key.artifactMtimeNanos)"
    let digest = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    return directory.appendingPathComponent("\(digest).json")
  }
}

extension CoreMLPlacement {
  @available(macOS 14.4, iOS 17.4, *)
  static func read(url: URL, configuration: MLModelConfiguration) async throws -> CoreMLPlacement {
    let plan = try await MLComputePlan.load(contentsOf: url, configuration: configuration)
    var ane = 0
    var cpu = 0
    var gpu = 0
    var unknown = 0
    var aneCompute = 0
    var cpuCompute = 0
    var aneCost = 0.0
    var cpuCost = 0.0
    func count(_ usage: MLComputePlan.DeviceUsage?, compute: Bool = false, cost: Double = 0) {
      guard let usage else {
        unknown += 1
        return
      }
      switch usage.preferred {
      case .neuralEngine:
        ane += 1
        aneCost += cost
        if compute { aneCompute += 1 }
      case .cpu:
        cpu += 1
        cpuCost += cost
        if compute { cpuCompute += 1 }
      case .gpu: gpu += 1
      @unknown default: unknown += 1
      }
    }
    func walk(_ block: MLModelStructure.Program.Block) {
      for operation in block.operations {
        // Constants have no scheduled device; do not count them as unknown placement.
        let name =
          operation.operatorName.split(separator: ".").last.map(String.init)
          ?? operation.operatorName
        if name != "const" {
          count(
            plan.deviceUsage(for: operation), compute: ["conv", "linear", "matmul"].contains(name),
            cost: plan.estimatedCost(of: operation)?.weight ?? 0)
        }
        for child in operation.blocks { walk(child) }
      }
    }
    func walkStructure(_ structure: MLModelStructure) {
      switch structure {
      case .program(let program):
        for function in program.functions.values { walk(function.block) }
      case .neuralNetwork(let network):
        for layer in network.layers { count(plan.deviceUsage(for: layer)) }
      case .pipeline(let pipeline):
        for child in pipeline.subModels { walkStructure(child) }
      case .unsupported: unknown += 1
      @unknown default: unknown += 1
      }
    }
    walkStructure(plan.modelStructure)
    return CoreMLPlacement(
      neuralEngineOperations: ane, cpuOperations: cpu, gpuOperations: gpu,
      unknownOperations: unknown, neuralEngineComputeOperations: aneCompute,
      cpuComputeOperations: cpuCompute, neuralEngineEstimatedCost: aneCost,
      cpuEstimatedCost: cpuCost)
  }

  /// Reject CPU fallback, retrying one fresh load before failing closed.
  static func loadEncoder(
    url: URL,
    modelId: String,
    cache: CoreMLPlacementCache = .shared
  ) async throws -> (MLModel, CoreMLPlacement) {
    guard #available(macOS 14.4, iOS 17.4, *) else {
      throw StreamingASRError.unavailable(
        "Verified ANE placement requires macOS 14.4 / iOS 17.4 or newer")
    }
    for attempt in 1...2 {
      let config = MLModelConfiguration()
      config.computeUnits = .cpuAndNeuralEngine
      var model: MLModel? = try await ASRLoadStage(modelId: modelId, component: "encoder", phase: "model-load", attempt: attempt).measureAsync {
        try await MLModel.load(contentsOf: url, configuration: config)
      }
      if attempt == 1, let cached = cache.read(url: url, modelId: modelId, computeUnits: config.computeUnits), let model {
        VoxLog.engine.info(
          "CoreML placement cached model=\(modelId) ane=\(cached.neuralEngineOperations) cpu=\(cached.cpuOperations) gpu=\(cached.gpuOperations) aneCostFraction=\(cached.neuralEngineCostFraction ?? 0)"
        )
        return (model, cached)
      }
      let placement = try await ASRLoadStage(modelId: modelId, component: "encoder", phase: "compute-plan", attempt: attempt).measureAsync {
        try await read(url: url, configuration: config)
      }
      VoxLog.engine.info(
        "CoreML placement model=\(modelId) attempt=\(attempt) ane=\(placement.neuralEngineOperations) cpu=\(placement.cpuOperations) gpu=\(placement.gpuOperations) unknown=\(placement.unknownOperations) aneCompute=\(placement.neuralEngineComputeOperations) cpuCompute=\(placement.cpuComputeOperations) aneCostFraction=\(placement.neuralEngineCostFraction ?? 0)"
      )
      if placement.verified, let model {
        cache.write(placement, url: url, modelId: modelId, computeUnits: config.computeUnits)
        return (model, placement)
      }
      model = nil  // Release the failed instance before retrying; never keep a CPU duplicate.
      VoxLog.engine.warning(
        "Encoder ANE placement failed model=\(modelId); \(attempt == 1 ? "retrying" : "refusing CPU fallback")"
      )
    }
    throw StreamingASRError.unavailable(
      "Encoder has no verified Neural Engine placement after two loads: \(modelId)")
  }
}
