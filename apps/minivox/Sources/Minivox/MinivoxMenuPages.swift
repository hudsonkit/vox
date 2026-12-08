import AppKit
import SwiftUI
import VoxCore

struct MinivoxSettingsView: View {
    @ObservedObject var model: MinivoxModel

    @AppStorage("minivox.appearance") private var appearanceRawValue = MinivoxAppearance.system.rawValue
    @AppStorage(MinivoxModel.autoPasteDefaultsKey) private var autoPaste = true
    @AppStorage(MinivoxModel.warmUpOnLaunchDefaultsKey) private var warmUpOnLaunch = false
    @Environment(\.colorScheme) private var systemColorScheme

    /// Shared with the standalone Settings window so both surfaces fit without scrolling.
    static let preferredWidth: CGFloat = 400
    static let preferredHeight: CGFloat = 390

    private enum Metrics {
        static let rowHeight: CGFloat = 44
        static let iconWidth: CGFloat = 16
        static let trailingControlWidth: CGFloat = 182
        static let cardPadding: CGFloat = 12
        static let cornerRadius: CGFloat = 10
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    dictationSection
                    behaviorSection

                    if model.isCapturingShortcut || !model.statusMessage.isEmpty {
                        Text(model.statusMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 2)
                    }
                }
                .padding(14)
            }
            .scrollIndicators(.automatic)

            HStack {
                Text("Minivox \(version) · local-first")
                Spacer()
            }
            .font(.system(size: 10, weight: .regular, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(palette.strip)
            .overlay(alignment: .top) {
                Rectangle().fill(palette.border).frame(height: 0.5)
            }
        }
        .frame(height: Self.preferredHeight)
        .background(palette.background)
        .environment(\.colorScheme, effectiveColorScheme)
        .preferredColorScheme(selectedAppearance.colorScheme)
        .onAppear {
            model.refreshAutoPasteAccess()
            model.refreshInputDevices()
            model.refreshMicrophoneAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Permissions are usually granted in System Settings; re-check when the user comes back.
            model.refreshAutoPasteAccess()
            model.refreshMicrophoneAvailability()
        }
        .onDisappear {
            model.cancelShortcutCapture()
        }
    }

    // MARK: Sections

    /// The three things people come to Settings for: which model, which mic, which shortcut.
    private var dictationSection: some View {
        section("Dictation") {
            row(
                icon: "cpu",
                title: "Model",
                detail: modelDetail,
                detailTint: model.asrReadyInMemory ? Color.green : nil
            ) {
                HStack(spacing: 6) {
                    if !model.asrReadyInMemory {
                        Button {
                            model.warmASR()
                        } label: {
                            if model.isWarmingASR {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "flame")
                                    .font(.system(size: 10, weight: .medium))
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .disabled(model.isRecording || model.isWorking || model.isWarmingASR)
                        .help("Warm up \(model.selectedModel.title) now")
                        .accessibilityLabel(model.isWarmingASR ? "Warming up model" : "Warm up model now")
                    }

                    MinivoxModelPicker(model: model)
                        .controlSize(.small)
                }
            }

            divider

            row(
                icon: "mic",
                title: "Microphone",
                detail: microphoneDetail,
                detailTint: microphoneNeedsAttention ? palette.accent : nil
            ) {
                HStack(spacing: 6) {
                    if microphoneNeedsAttention {
                        Button("Open") {
                            openPrivacySettings("Privacy_Microphone")
                        }
                        .controlSize(.small)
                        .help("Open Privacy & Security › Microphone")
                        .accessibilityLabel("Open microphone privacy settings")
                    }

                    Picker(
                        "Microphone",
                        selection: Binding(
                            get: { model.preferredInputDeviceId },
                            set: { model.updatePreferredInputDeviceId($0) }
                        )
                    ) {
                        Text("System default").tag("")

                        ForEach(model.inputDevices) { device in
                            Text(device.isSystemDefault ? "\(device.name) · default" : device.name)
                                .tag(device.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: Metrics.trailingControlWidth)
                    .help(model.effectiveInputDeviceLabel)
                    .accessibilityLabel("Microphone")
                    .accessibilityValue(model.effectiveInputDeviceLabel)
                }
            }

            divider

            row(
                icon: "keyboard",
                title: "Shortcut",
                detail: model.isCapturingShortcut ? "Press a combo · Esc cancels" : "Click to change"
            ) {
                HStack(spacing: 6) {
                    shortcutButton

                    if model.dictationShortcut != nil && !model.isCapturingShortcut {
                        Button {
                            model.disableShortcut()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Clear shortcut")
                        .accessibilityLabel("Clear dictation shortcut")
                    }
                }
            }
        }
    }

    private var behaviorSection: some View {
        section("Behavior") {
            row(
                icon: "doc.on.clipboard",
                title: "Paste automatically",
                detail: autoPasteDetail,
                detailTint: autoPasteNeedsAccess ? palette.accent : nil
            ) {
                HStack(spacing: 8) {
                    if autoPasteNeedsAccess {
                        Button("Allow") {
                            model.requestAutoPasteAccess()
                        }
                        .controlSize(.small)
                        .help("Allow Minivox in Privacy & Security › Accessibility")
                        .accessibilityLabel("Allow Accessibility access for auto-paste")
                    }

                    Toggle("Paste automatically", isOn: $autoPaste)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .tint(palette.accent)
                        .onChange(of: autoPaste) { _, isEnabled in
                            model.autoPastePreferenceDidChange(isEnabled: isEnabled)
                        }
                }
            }

            divider

            row(icon: "bolt", title: "Warm up on launch", detail: "Load the selected model") {
                Toggle("Warm up on launch", isOn: $warmUpOnLaunch)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(palette.accent)
            }

            divider

            row(icon: "circle.lefthalf.filled", title: "Appearance", detail: nil) {
                Picker("Appearance", selection: $appearanceRawValue) {
                    Image(systemName: "circle.lefthalf.filled")
                        .accessibilityLabel("System")
                        .tag(MinivoxAppearance.system.rawValue)
                    Image(systemName: "sun.max")
                        .accessibilityLabel("Light")
                        .tag(MinivoxAppearance.light.rawValue)
                    Image(systemName: "moon")
                        .accessibilityLabel("Dark")
                        .tag(MinivoxAppearance.dark.rawValue)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 108)
                .tint(palette.accent)
                .help("System, light or dark")
            }
        }
    }

    private var shortcutButton: some View {
        Button {
            if model.isCapturingShortcut {
                model.cancelShortcutCapture()
            } else {
                model.beginShortcutCapture()
            }
        } label: {
            Text(
                model.isCapturingShortcut
                    ? "Recording…"
                    : model.dictationShortcut?.title ?? "Set"
            )
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .padding(.horizontal, 10)
            .frame(minWidth: 54, minHeight: 24)
            .background(
                model.isCapturingShortcut ? palette.accent.opacity(0.16) : palette.controlSurface,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        model.isCapturingShortcut ? palette.accent.opacity(0.6) : palette.border,
                        lineWidth: 0.5
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(model.isCapturingShortcut ? "Press a key combo, or click to cancel" : "Change the dictation shortcut")
        .accessibilityLabel("Dictation shortcut")
        .accessibilityValue(
            model.isCapturingShortcut ? "Recording" : model.dictationShortcut?.title ?? "Not set"
        )
        .accessibilityHint(model.isCapturingShortcut ? "Press a key combination, or activate to cancel" : "Activate to record a new shortcut")
    }

    // MARK: Building blocks

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .tracking(1.4)
                .foregroundStyle(.secondary)
                .padding(.leading, 2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(title)

            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, Metrics.cardPadding)
            .background(palette.card, in: RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 0.5)
            }
        }
    }

    private func row<Trailing: View>(
        icon: String,
        title: String,
        detail: String?,
        detailTint: Color? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: Metrics.iconWidth)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .lineLimit(1)

                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(detailTint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            trailing()
        }
        .frame(minHeight: Metrics.rowHeight)
        .accessibilityElement(children: .contain)
    }

    private var divider: some View {
        Rectangle()
            .fill(palette.border)
            .frame(height: 0.5)
            // Inset past the icon column so rows read as one aligned list.
            .padding(.leading, Metrics.iconWidth + 10)
    }

    // MARK: Derived copy

    private var modelDetail: String {
        if model.isWarmingASR { return "Loading on device…" }
        return "\(model.modelAvailability) · on device"
    }

    private var microphoneNeedsAttention: Bool {
        model.microphonePermission == "denied" || model.microphonePermission == "restricted"
    }

    private var microphoneDetail: String {
        switch model.microphonePermission {
        case "authorized": "Access granted"
        case "not_determined": "Asks on first dictation"
        case "denied": "Access denied"
        case "restricted": "Access restricted"
        default: "Access unavailable"
        }
    }

    private var autoPasteNeedsAccess: Bool {
        autoPaste && !model.autoPasteAccessGranted
    }

    private var autoPasteDetail: String {
        if !autoPaste { return "Copy only" }
        return model.autoPasteAccessGranted ? "Insert in active app" : "Needs Accessibility"
    }

    private func openPrivacySettings(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private var selectedAppearance: MinivoxAppearance {
        MinivoxAppearance(rawValue: appearanceRawValue) ?? .system
    }

    private var effectiveColorScheme: ColorScheme {
        selectedAppearance.colorScheme ?? systemColorScheme
    }

    private var palette: MinivoxPalette {
        MinivoxPalette(colorScheme: effectiveColorScheme)
    }
}

struct MinivoxHistoryView: View {
    @ObservedObject var model: MinivoxModel

    @AppStorage("minivox.appearance") private var appearanceRawValue = MinivoxAppearance.system.rawValue
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var isConfirmingClear = false

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if model.historyRecords.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "clock")
                            .font(.system(size: 20, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text("No dictations yet")
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                        Text("Finished transcripts stay on this Mac.")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.historyRecords.enumerated()), id: \.element.id) { index, record in
                                historyRow(record)

                                if index < model.historyRecords.count - 1 {
                                    Rectangle()
                                        .fill(palette.border)
                                        .frame(height: 0.5)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Text("\(model.historyRecords.count) dictation\(model.historyRecords.count == 1 ? "" : "s") · local")
                Spacer()

                if !model.historyRecords.isEmpty {
                    Button("Clear all", role: .destructive) {
                        isConfirmingClear = true
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                }
            }
            .font(.system(size: 8.5, weight: .regular, design: .monospaced))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(palette.strip)
            .overlay(alignment: .top) {
                Rectangle().fill(palette.border).frame(height: 0.5)
            }
        }
        .frame(height: 240)
        .background(palette.background)
        .environment(\.colorScheme, effectiveColorScheme)
        .preferredColorScheme(selectedAppearance.colorScheme)
        .task {
            model.loadHistory()
        }
        .alert("Clear Minivox history?", isPresented: $isConfirmingClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear all", role: .destructive) {
                model.clearHistory()
            }
        } message: {
            Text("This removes Minivox dictations stored on this Mac.")
        }
    }

    private func historyRow(_ record: SpeechHistoryRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Text(record.text ?? "")
                    .font(.system(size: 12, weight: .regular, design: .rounded))
                    .lineSpacing(3)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(relativeDate(record.completedAt))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            Button {
                model.copyHistoryRecord(record)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 26, height: 26)
                    .background(palette.controlSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 0.5)
                    }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Copy")
        }
        .padding(.vertical, 12)
    }

    private func relativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private var selectedAppearance: MinivoxAppearance {
        MinivoxAppearance(rawValue: appearanceRawValue) ?? .system
    }

    private var effectiveColorScheme: ColorScheme {
        selectedAppearance.colorScheme ?? systemColorScheme
    }

    private var palette: MinivoxPalette {
        MinivoxPalette(colorScheme: effectiveColorScheme)
    }
}
