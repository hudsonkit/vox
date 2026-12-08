import SwiftUI

struct MinivoxModelPicker: View {
    @ObservedObject var model: MinivoxModel

    var body: some View {
        Picker("Transcription model", selection: Binding(
            get: { model.selectedModel },
            set: { model.selectModel($0) }
        )) {
            ForEach(MinivoxTranscriptionModel.allCases, id: \.self) { choice in
                Text(choice.title).tag(choice)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .disabled(!model.canSwitchModel)
        .accessibilityLabel("Transcription model")
        .accessibilityValue(model.selectedModel.title)
        .help(helpText)
    }

    private var helpText: String {
        if model.isWarmingASR { return "Wait for the model to finish loading before switching" }
        return model.canSwitchModel ? "Choose the on-device transcription model" : "Finish the current dictation to switch models"
    }
}
