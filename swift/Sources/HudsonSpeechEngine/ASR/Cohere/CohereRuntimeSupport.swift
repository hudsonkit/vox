// Cohere Transcribe CoreML runtime support types for HudsonSpeechEngine.
// CohereAsrConfig.swift, CoherePipeline.swift, and CohereWordAligner.swift are
// adapted from FluidInference/FluidAudio (Apache License 2.0).
import Accelerate
import Foundation
import VoxCore

enum Float16Conversion {
    static func toFloat32(src: UnsafePointer<UInt16>, dst: UnsafeMutablePointer<Float>, count: Int) {
        guard count > 0 else { return }
        var srcBuffer = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: src),
            height: 1,
            width: vImagePixelCount(count),
            rowBytes: count * MemoryLayout<UInt16>.stride
        )
        var dstBuffer = vImage_Buffer(
            data: UnsafeMutableRawPointer(dst),
            height: 1,
            width: vImagePixelCount(count),
            rowBytes: count * MemoryLayout<Float>.stride
        )
        vImageConvert_Planar16FtoPlanarF(&srcBuffer, &dstBuffer, 0)
    }

    static func fromFloat32(src: UnsafePointer<Float>, dst: UnsafeMutablePointer<UInt16>, count: Int) {
        guard count > 0 else { return }
        var srcBuffer = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: src),
            height: 1,
            width: vImagePixelCount(count),
            rowBytes: count * MemoryLayout<Float>.stride
        )
        var dstBuffer = vImage_Buffer(
            data: UnsafeMutableRawPointer(dst),
            height: 1,
            width: vImagePixelCount(count),
            rowBytes: count * MemoryLayout<UInt16>.stride
        )
        vImageConvert_PlanarFtoPlanar16F(&srcBuffer, &dstBuffer, 0)
    }
}

public struct CohereWordTiming: Codable, Sendable, Equatable {
    public let word: String
    public let startTime: TimeInterval
    public let endTime: TimeInterval

    public init(word: String, startTime: TimeInterval, endTime: TimeInterval) {
        self.word = word
        self.startTime = startTime
        self.endTime = endTime
    }
}

public struct CohereTokenTiming: Codable, Sendable, Equatable {
    public let token: String
    public let tokenId: Int
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let confidence: Float

    public init(
        token: String,
        tokenId: Int,
        startTime: TimeInterval,
        endTime: TimeInterval,
        confidence: Float
    ) {
        self.token = token
        self.tokenId = tokenId
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
    }
}

struct CoherePipelineLogger: Sendable {
    let category: String

    func info(_ message: String) {
        VoxLog.engine.info("[\(category)] \(message)")
    }

    func warning(_ message: String) {
        VoxLog.engine.warning("[\(category)] \(message)")
    }

    func error(_ message: String) {
        VoxLog.engine.error("[\(category)] \(message)")
    }

    func debug(_ message: String) {
        VoxLog.engine.debug("[\(category)] \(message)")
    }
}

enum CohereModelNames {
    static let encoderCompiledFile = "cohere_encoder.mlmodelc"
    static let encoderV2CompiledFile = "cohere_encoder_v2.mlmodelc"
    static let alignmentHeadCompiledFile = "cohere_alignment_head.mlmodelc"
    static let alignmentTokenizer = "alignment_tokenizer.json"
    static let decoderCacheExternalCompiledFile = "cohere_decoder_cache_external.mlmodelc"
    static let decoderCacheExternalV2CompiledFile = "cohere_decoder_cache_external_v2.mlmodelc"
    static let decoderCacheExternalV3CompiledFile = "cohere_decoder_cache_external_v3.mlmodelc"
    static let vocabFile = "vocab.json"
}
