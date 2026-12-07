import RegentsCore
import SwiftUI

/// LM Studio-style Inference Parameter, System Prompt, and KV Context Inspector
/// controlling both on-device `Inkling-2-Mini` and Venice / Boundless remote models.
struct InferenceInspectorSheet: View {
    @Bindable var model: AppModel
    let threadID: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presetSelection = 0
    @State private var parameters: InferenceParameters
    @State private var systemPrompt: String
    @State private var stopSequencesText: String
    @State private var effort: ReasoningEffort
    private let isLocalInkling: Bool

    init(model: AppModel, thread: ChatThread) {
        self.model = model
        self.threadID = thread.id
        _parameters = State(initialValue: thread.parameters)
        _systemPrompt = State(initialValue: thread.systemPrompt)
        _stopSequencesText = State(initialValue: thread.parameters.stopSequences.joined(separator: ", "))
        if case .onDeviceInkling(let e) = thread.route {
            _effort = State(initialValue: e)
            self.isLocalInkling = true
        } else {
            _effort = State(initialValue: .medium)
            self.isLocalInkling = false
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                // MARK: - Sampling Presets
                RegentSection("Quick Presets") {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: RegentSpacing.compact) { presetButtons.fixedSize(horizontal: true, vertical: false) }
                        VStack(alignment: .leading, spacing: RegentSpacing.compact) { presetButtons }
                    }
                    .padding(.vertical, RegentSpacing.xxxs)
                }

                // MARK: - Inkling Reasoning Effort
                if isLocalInkling {
                    RegentSection {
                        ReasoningEffortPicker(selection: $effort)
                    } header: {
                        Text("Inkling 2 Mini Reasoning")
                    } footer: {
                        Text("Choose how much time Inkling spends reasoning before it answers.")
                    }
                }

                // MARK: - Sampling Sliders
                RegentSection {
                    sliderRow(
                        title: "Temperature",
                        readout: parameters.temperature <= 0.0001
                            ? "0.00 (Greedy)"
                            : String(format: "%.2f", parameters.temperature),
                        value: $parameters.temperature,
                        range: 0.0...1.5,
                        step: 0.05
                    )

                    sliderRow(
                        title: "Top-P (Nucleus)",
                        readout: String(format: "%.2f", parameters.topP),
                        value: $parameters.topP,
                        range: 0.1...1.0,
                        step: 0.05
                    )

                    VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                        HStack {
                            Text("Top-K")
                                .font(.regentBody(14))
                            Spacer()
                            Text(parameters.topK == 0 ? "Off" : "\(parameters.topK)")
                                .font(.regentMono(13))
                                .monospacedDigit()
                                .contentTransition(reduceMotion ? .identity : .numericText())
                                .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: parameters.topK)
                                .foregroundStyle(.regentAccent)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(parameters.topK) },
                                set: { parameters.topK = Int($0.rounded()) }
                            ),
                            in: 0...100,
                            step: 5
                        )
                        .regentAccentTint()
                        .accessibilityLabel("Top K")
                        .accessibilityValue(parameters.topK == 0 ? "Off" : "\(parameters.topK)")
                    }

                    sliderRow(
                        title: "Repetition Penalty",
                        readout: String(format: "%.2f", parameters.repetitionPenalty),
                        value: $parameters.repetitionPenalty,
                        range: 1.0...1.5,
                        step: 0.02
                    )

                    VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                        HStack {
                            Text("Max Output Tokens")
                                .font(.regentBody(14))
                            Spacer()
                            Text("\(parameters.maxTokens)")
                                .font(.regentMono(13))
                                .monospacedDigit()
                                .contentTransition(reduceMotion ? .identity : .numericText())
                                .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: parameters.maxTokens)
                                .foregroundStyle(.regentAccent)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(parameters.maxTokens) },
                                set: { parameters.maxTokens = Int($0.rounded()) }
                            ),
                            in: 128...4096,
                            step: 128
                        )
                        .regentAccentTint()
                        .accessibilityLabel("Maximum output tokens")
                        .accessibilityValue("\(parameters.maxTokens)")
                    }

                    TextField("Stop sequences (comma-separated)", text: $stopSequencesText)
                        .font(.regentMono(13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Sampling Parameters")
                } footer: {
                    Text("Temperature 0.00 + Repetition Penalty 1.00 uses Inkling's zero-allocation MLX argmax fast path for maximum tok/s on iPhone.")
                }

                // MARK: - System Prompt & Presets
                RegentSection {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: RegentSpacing.compact) {
                            ForEach(SystemPromptPreset.catalog) { preset in
                                Button {
                                    systemPrompt = preset.prompt
                                } label: {
                                    Label(preset.name, systemImage: preset.symbol)
                                        .font(.regentMedium(12))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(systemPrompt == preset.prompt ? chapter.key : Color.regentTextMuted)
                            }
                        }
                    }

                    TextEditor(text: $systemPrompt)
                        .font(.regentBody(14))
                        .foregroundStyle(Color.regentProse)
                        .frame(minHeight: 100)
                        .accessibilityLabel("System prompt")
                } header: {
                    Text("System Prompt")
                } footer: {
                    Text("Applied to this thread. On-device local USER.md / MEMORY.md notes are appended automatically in Local mode only.")
                }

                // MARK: - KV Cache Controls
                if isLocalInkling {
                    RegentSection("KV Prefix Cache") {
                        LabeledContent("Resident Context Tokens", value: "\(model.engineSnapshot.kvCacheTokens)")
                        Button("Clear KV Cache") {
                            Task { await model.clearLocalKVCache() }
                        }
                    }
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Model Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        var updated = parameters
                        updated.stopSequences = stopSequencesText
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        model.updateThreadParameters(
                            updated,
                            systemPrompt: systemPrompt,
                            effortOverride: isLocalInkling ? effort : nil,
                            for: threadID
                        )
                        dismiss()
                    }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: presetSelection)
        .regentSheet()
    }

    @ViewBuilder
    private var presetButtons: some View {
        presetChip("Exact", active: parameters == .deterministicCode) {
            parameters = .deterministicCode
        }
        presetChip("Balanced", active: parameters == .balanced) {
            parameters = .balanced
        }
        presetChip("Creative", active: parameters == .creative) {
            parameters = .creative
        }
    }

    private func presetChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title) {
            guard !active else { return }
            action()
            presetSelection += 1
        }
        .font(.regentMedium(12))
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(active ? chapter.key : Color.regentTextMuted)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func sliderRow(
        title: String,
        readout: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
            HStack {
                Text(title).font(.regentBody(14))
                Spacer()
                Text(readout)
                    .font(.regentMono(13))
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: readout)
                    .foregroundStyle(.regentAccent)
            }
            Slider(value: value, in: range, step: step)
                .regentAccentTint()
                .accessibilityLabel(title)
                .accessibilityValue(readout)
        }
    }
}
