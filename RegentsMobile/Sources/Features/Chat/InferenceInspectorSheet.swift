import RegentsCore
import SwiftUI

/// LM Studio-style Inference Parameter, System Prompt, and KV Context Inspector
/// controlling both on-device `Inkling-2-Mini` and Venice / Boundless remote models.
struct InferenceInspectorSheet: View {
    @Bindable var model: AppModel
    let threadID: UUID
    @Environment(\.dismiss) private var dismiss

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
                Section("Quick Presets") {
                    HStack(spacing: 8) {
                        presetChip("Code / Exact", active: parameters == .deterministicCode) {
                            parameters = .deterministicCode
                        }
                        presetChip("Balanced", active: parameters == .balanced) {
                            parameters = .balanced
                        }
                        presetChip("Creative", active: parameters == .creative) {
                            parameters = .creative
                        }
                    }
                    .padding(.vertical, 2)
                }

                // MARK: - Inkling Reasoning Effort
                if isLocalInkling {
                    Section {
                        Picker("Thinking Effort", selection: $effort) {
                            ForEach(ReasoningEffort.allCases) { item in
                                Text(item.label).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                    } header: {
                        Text("Inkling 2 Mini Reasoning")
                    } footer: {
                        Text("Sets Inkling's native chat_template thinking effort level (0 / 0.2 / 0.7 / 0.9).")
                    }
                }

                // MARK: - Sampling Sliders
                Section {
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

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Top-K")
                                .font(.regentBody(14))
                            Spacer()
                            Text(parameters.topK == 0 ? "Off" : "\(parameters.topK)")
                                .font(.regentMono(13))
                                .foregroundStyle(Color.regentAccent)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(parameters.topK) },
                                set: { parameters.topK = Int($0.rounded()) }
                            ),
                            in: 0...100,
                            step: 5
                        )
                    }

                    sliderRow(
                        title: "Repetition Penalty",
                        readout: String(format: "%.2f", parameters.repetitionPenalty),
                        value: $parameters.repetitionPenalty,
                        range: 1.0...1.5,
                        step: 0.02
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Max Output Tokens")
                                .font(.regentBody(14))
                            Spacer()
                            Text("\(parameters.maxTokens)")
                                .font(.regentMono(13))
                                .foregroundStyle(Color.regentAccent)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(parameters.maxTokens) },
                                set: { parameters.maxTokens = Int($0.rounded()) }
                            ),
                            in: 128...4096,
                            step: 128
                        )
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
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(SystemPromptPreset.catalog) { preset in
                                Button {
                                    systemPrompt = preset.prompt
                                } label: {
                                    Label(preset.name, systemImage: preset.symbol)
                                        .font(.regentMedium(12))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(systemPrompt == preset.prompt ? Color.regentAccent : Color.regentTextMuted)
                            }
                        }
                    }

                    TextEditor(text: $systemPrompt)
                        .font(.regentBody(14))
                        .frame(minHeight: 100)
                } header: {
                    Text("System Prompt")
                } footer: {
                    Text("Applied to this thread. On-device local USER.md / MEMORY.md notes are appended automatically in Local mode only.")
                }

                // MARK: - KV Cache Controls
                if isLocalInkling {
                    Section("KV Prefix Cache") {
                        LabeledContent("Resident Context Tokens", value: "\(model.engineSnapshot.kvCacheTokens)")
                        Button("Clear KV Cache") {
                            Task { await model.clearLocalKVCache() }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.regentBg)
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
    }

    private func presetChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.regentMedium(12))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(active ? Color.regentAccent : Color.regentTextMuted)
    }

    private func sliderRow(
        title: String,
        readout: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.regentBody(14))
                Spacer()
                Text(readout)
                    .font(.regentMono(13))
                    .foregroundStyle(Color.regentAccent)
            }
            Slider(value: value, in: range, step: step)
        }
    }
}
