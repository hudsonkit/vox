import Foundation
import VoxEngine

enum MinivoxTranscriptionModel: String, CaseIterable {
    case parakeet = "parakeet:v3"
    case cohereNano = "cohere:transcribe-2-nano"

    static let defaultsKey = "minivox.transcriptionModel"

    static func saved(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .parakeet
    }

    var title: String {
        switch self {
        case .parakeet: "Parakeet v3"
        case .cohereNano: "Cohere Nano"
        }
    }

    func makeEngine() -> EngineManager {
        switch self {
        case .parakeet: EngineManager(provider: ParakeetProvider())
        case .cohereNano: EngineManager(provider: CohereProvider())
        }
    }
}
