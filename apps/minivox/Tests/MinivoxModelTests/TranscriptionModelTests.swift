import Foundation
import Testing
@testable import Minivox

@Test func restoresSavedModelAndHandlesMissingOrObsoletePreferences() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(MinivoxTranscriptionModel.saved(in: defaults) == .parakeet)
    defaults.set("obsolete", forKey: MinivoxTranscriptionModel.defaultsKey)
    #expect(MinivoxTranscriptionModel.saved(in: defaults) == .parakeet)
    for choice in MinivoxTranscriptionModel.allCases {
        defaults.set(choice.rawValue, forKey: MinivoxTranscriptionModel.defaultsKey)
        #expect(MinivoxTranscriptionModel.saved(in: defaults) == choice)
    }
}

@Test(arguments: MinivoxTranscriptionModel.allCases)
func engineProvidesSelectedModel(_ choice: MinivoxTranscriptionModel) async {
    let models = await choice.makeEngine().models()
    #expect(models.contains { $0.id == choice.rawValue })
}

@Test(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MINIVOX_TEST_LOCAL_MODELS"] == "1"),
      arguments: MinivoxTranscriptionModel.allCases)
func transcribesKnownPhraseWithInstalledModel(_ choice: MinivoxTranscriptionModel) async throws {
    let phrase = "The silver key is on the kitchen table."
    let audio = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).aiff")
    defer { try? FileManager.default.removeItem(at: audio) }
    let say = Process()
    say.executableURL = URL(filePath: "/usr/bin/say")
    say.arguments = ["-v", "Samantha", "-o", audio.path, phrase]
    try say.run()
    say.waitUntilExit()
    try #require(say.terminationStatus == 0)
    let engine = choice.makeEngine()
    let model = await engine.models().first { $0.id == choice.rawValue }
    try #require(model?.installed == true, "Install \(choice.title) before running the audio test")
    let result = try await engine.transcribe(url: audio, modelId: choice.rawValue)
    #expect(result.text.split(whereSeparator: { !$0.isLetter }).map { $0.lowercased() } ==
            phrase.split(whereSeparator: { !$0.isLetter }).map { $0.lowercased() },
            "\(choice.title) produced: \(result.text)")
}
