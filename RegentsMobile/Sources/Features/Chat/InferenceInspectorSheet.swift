import RegentsCore
import SwiftUI

struct InferenceInspectorSheet: View {
    @Environment(ChatStore.self) private var chat
    let threadID: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var parameters: InferenceParameters
    @State private var systemPrompt: String
    @State private var stopSequencesText: String
    @State private var effort: ReasoningEffort
    private let localModelName: String?

    private enum SamplingPreset: String, Identifiable {
        case exact = "Exact", balanced = "Balanced", creative = "Creative", custom = "Custom"
        static let selectable: [Self] = [.exact, .balanced, .creative]
        var id: Self { self }
        var parameters: InferenceParameters? {
            switch self { case .exact: .deterministicCode; case .balanced: .balanced; case .creative: .creative; case .custom: nil }
        }
        static func match(_ p: InferenceParameters) -> Self {
            p == .deterministicCode ? .exact : (p == .balanced ? .balanced : (p == .creative ? .creative : .custom))
        }
    }

    init(thread: ChatThread) {
        self.threadID = thread.id
        _parameters = State(initialValue: thread.parameters)
        _systemPrompt = State(initialValue: thread.systemPrompt)
        _stopSequencesText = State(initialValue: thread.parameters.stopSequences.joined(separator: ", "))
        if let modelID = thread.route.onDeviceModelID, let e = thread.route.onDeviceEffort {
            _effort = State(initialValue: e); localModelName = modelID.displayName
        } else {
            _effort = State(initialValue: .medium); localModelName = nil
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                RegentSection("Quick Presets") {
                    RegentPillPicker(
                        SamplingPreset.selectable,
                        selection: Binding(
                            get: { SamplingPreset.match(parameters) },
                            set: { if let p = $0.parameters { parameters = p } }
                        )
                    ) { $0.rawValue }
                    .padding(.vertical, RegentSpacing.xxxs)
                }

                if let localModelName {
                    RegentSection {
                        ReasoningEffortPicker(selection: $effort)
                    } header: { Text("\(localModelName) Reasoning") } footer: {
                        Text("Choose how much time \(localModelName) spends reasoning before it answers.")
                    }
                }

                RegentSection {
                    sliderRow("Temperature", readout: parameters.temperature <= 0.0001 ? "0.00 (Greedy)" : String(format: "%.2f", parameters.temperature),
                              value: $parameters.temperature, range: 0...1.5, step: 0.05)
                    sliderRow("Top-P (Nucleus)", readout: String(format: "%.2f", parameters.topP),
                              value: $parameters.topP, range: 0.1...1.0, step: 0.05)
                    sliderRow("Top-K", readout: parameters.topK == 0 ? "Off" : "\(parameters.topK)",
                              value: Binding(get: { Double(parameters.topK) }, set: { parameters.topK = Int($0.rounded()) }),
                              range: 0...100, step: 5, a11yLabel: "Top K")
                    sliderRow("Repetition Penalty", readout: String(format: "%.2f", parameters.repetitionPenalty),
                              value: $parameters.repetitionPenalty, range: 1.0...1.5, step: 0.02)
                    sliderRow("Max Output Tokens", readout: "\(parameters.maxTokens)",
                              value: Binding(get: { Double(parameters.maxTokens) }, set: { parameters.maxTokens = Int($0.rounded()) }),
                              range: 128...4096, step: 128, a11yLabel: "Maximum output tokens")
                    TextField("Stop sequences (comma-separated)", text: $stopSequencesText)
                        .font(.regentMono(13)).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("Sampling Parameters") } footer: {
                    Text("Temperature 0.00 + Repetition Penalty 1.00 uses Inkling's zero-allocation MLX argmax fast path for maximum tok/s on iPhone.")
                }

                RegentSection {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: RegentSpacing.compact) {
                            ForEach(SystemPromptPreset.catalog) { preset in
                                Button { systemPrompt = preset.prompt } label: {
                                    Label(preset.name, systemImage: preset.symbol).font(.regentMedium(12))
                                }
                                .buttonStyle(.bordered).controlSize(.small)
                                .tint(systemPrompt == preset.prompt ? chapter.key : Color.regentTextMuted)
                            }
                        }
                    }
                    TextEditor(text: $systemPrompt).font(.regentBody(14)).foregroundStyle(Color.regentProse)
                        .frame(minHeight: 100).accessibilityLabel("System prompt")
                } header: { Text("System Prompt") } footer: {
                    Text("Applied to this thread. On-device local USER.md / MEMORY.md notes are appended automatically in Local mode only.")
                }

                if localModelName != nil {
                    RegentSection("KV Prefix Cache") {
                        LabeledContent("Resident Context Tokens", value: "\(chat.engineSnapshot.kvCacheTokens)")
                        Button("Clear KV Cache") { Task { await chat.clearLocalKVCache() } }
                    }
                }
            }
            .regentGroupedList(.plain).navigationTitle("Model Controls").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                    RegentHelpButton(topic: .modelPicker)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        var updated = parameters
                        updated.stopSequences = stopSequencesText.split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        chat.updateThreadParameters(updated, systemPrompt: systemPrompt, effortOverride: localModelName != nil ? effort : nil, for: threadID)
                        dismiss()
                    }
                }
            }
        }
        .regentSheet()
    }

    private func sliderRow(
        _ title: String, readout: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, a11yLabel: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
            HStack {
                Text(title).font(.regentBody(14))
                Spacer()
                Text(readout).font(.regentMono(13)).monospacedDigit().foregroundStyle(.regentAccent)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: readout)
            }
            Slider(value: value, in: range, step: step).regentAccentTint()
                .accessibilityLabel(a11yLabel ?? title).accessibilityValue(readout)
        }
    }
}
