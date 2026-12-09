import RegentsCore
import SwiftUI

struct CloudRequestReviewSheet: View {
    let prepared: PreparedCloudRequest
    var isToolRound: Bool = false
    let onSend: (Bool) -> Void
    let onCancel: () -> Void

    @State private var autoApproveToolRounds = false

    var body: some View {
        NavigationStack {
            List {
                RegentSection("Destination") { CloudDestinationRows(provider: prepared.providerName, model: prepared.modelName, transport: prepared.transport) }
                RegentSection(isToolRound ? "Exact Outgoing Tool Output" : "Exact Outgoing Message") {
                    Text(prepared.outgoingText).font(.regentBody(14)).foregroundStyle(Color.regentProse).textSelection(.enabled)
                }
                RegentSection("Privacy Shield") {
                    HStack {
                        Image(systemName: prepared.replacementCount > 0 ? "checkmark.shield.fill" : "shield")
                            .foregroundStyle(prepared.replacementCount > 0 ? Color.regentSuccess : Color.regentTextMuted)
                        Text(prepared.replacementCount == 0 ? "No personal details replaced" : "\(prepared.replacementCount) detail(s) shielded with reversible aliases").font(.regentMedium(14))
                    }
                    AliasMapDisclosure(replacements: prepared.replacements)
                    Label(prepared.localContextExcludedNote, systemImage: "lock.iphone").font(.regentBody(12)).foregroundStyle(Color.regentTextMuted)
                }
                RegentSection("Included Context") {
                    Text(prepared.priorTurnCount == 0 ? "No earlier messages included." : "Includes \(prepared.priorTurnCount) earlier messages.")
                    if prepared.wireMessages.contains(where: { $0.role == "system" }) { Text("Thread instructions are included.").font(.regentBody(13)) }
                    if prepared.wireMessages.contains(where: { $0.role == "tool" }) { Text("Local tool results are included and Privacy-Shielded.").font(.regentBody(13)) }
                    if prepared.wireMessages.count > 1 { WireMessagesDisclosure(title: "Inspect all \(prepared.wireMessages.count) wire messages", messages: prepared.wireMessages, selectable: false) }
                }
                RegentSection {
                    if isToolRound {
                        Toggle("Auto-approve tool replies for this turn", isOn: $autoApproveToolRounds)
                            .regentAccentTint()
                            .font(.regentBody(14))
                    }
                    Button(isToolRound ? "Send Tool Output to \(prepared.providerName)" : "Send to \(prepared.providerName)") {
                        onSend(autoApproveToolRounds)
                    }.buttonStyle(RegentPrimaryButtonStyle())
                        .listRowInsets(RegentListInsets.buttonRow).listRowBackground(Color.clear)
                }
            }
            .regentGroupedList(.plain).navigationTitle(isToolRound ? "Review Tool Output" : "Review Cloud Request").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Cancel", action: onCancel)
                    RegentHelpButton(topic: .chat)
                }
            }
        }.regentSheet()
    }
}

struct SentCloudReceiptSheet: View {
    let receipt: SentCloudReceipt
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                RegentSection("Request details") {
                    if !receipt.hasConfirmedTransmission { Text("An earlier version recorded this request before checking whether it left your iPhone.") }
                    CloudDestinationRows(provider: receipt.providerName, model: receipt.modelName, transport: receipt.transport)
                    LabeledContent(receipt.hasConfirmedTransmission ? "Sent At" : "Prepared At", value: receipt.sentAt.formatted(date: .abbreviated, time: .shortened))
                }
                RegentSection(receipt.hasConfirmedTransmission ? "Text sent" : "Prepared text") { Text(receipt.outgoingText).font(.regentBody(14)).foregroundStyle(Color.regentProse).textSelection(.enabled) }
                RegentSection("Privacy Shield & Restoration") {
                    LabeledContent("Shielded Details", value: "\(receipt.replacementCount)")
                    LabeledContent("Restored in Reply", value: "\(receipt.restoredPlaceholderCount)")
                    Label(receipt.localContextExcludedNote, systemImage: "lock.iphone").font(.regentBody(12)).foregroundStyle(Color.regentTextMuted)
                    AliasMapDisclosure(replacements: receipt.replacements)
                }
                RegentSection(receipt.hasConfirmedTransmission ? "Sent messages (\(receipt.wireMessages.count))" : "Prepared messages (\(receipt.wireMessages.count))") {
                    WireMessagesDisclosure(title: "View messages", messages: receipt.wireMessages, selectable: true)
                }
            }
            .regentGroupedList(.plain).navigationTitle(receipt.hasConfirmedTransmission ? "What Regents Sent" : "Earlier Cloud Request").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .chat) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }.regentSheet(detents: [.medium, .large])
    }
}

private struct CloudDestinationRows: View {
    let provider, model, transport: String
    var body: some View { LabeledContent("Provider", value: provider); LabeledContent("Model", value: model); LabeledContent("Transport", value: transport) }
}

private struct AliasMapDisclosure: View {
    let replacements: [CloudRequestReplacement]
    @State private var isExpanded = false
    var body: some View {
        if !replacements.isEmpty {
            DisclosureGroup("Local alias map (\(replacements.count))", isExpanded: $isExpanded) {
                ForEach(replacements) { item in
                    RegentAdaptiveRow(alignment: .firstTextBaseline, horizontalSpacing: RegentSpacing.compact) {
                        Text(item.alias).font(.regentMono(12)).foregroundStyle(.regentAccent)
                    } trailing: {
                        HStack(spacing: RegentSpacing.xs) { Text("→").foregroundStyle(Color.regentTextMuted); Text(item.original).font(.regentBody(13)).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
        }
    }
}

private struct WireMessagesDisclosure: View {
    let title: String, messages: [CloudWireMessage], selectable: Bool
    @State private var isExpanded = false
    var body: some View {
        DisclosureGroup(title, isExpanded: $isExpanded) {
            ForEach(messages) { msg in
                VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                    let header = msg.toolName.map { "\(msg.role.uppercased()) · \($0)" } ?? msg.role.uppercased()
                    Text(header).font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                    if !msg.content.isEmpty {
                        if selectable { Text(msg.content).font(.regentBody(12)).foregroundStyle(Color.regentProse).textSelection(.enabled) }
                        else { Text(msg.content).font(.regentBody(12)).foregroundStyle(Color.regentProse) }
                    }
                    if !msg.toolCalls.isEmpty {
                        ForEach(msg.toolCalls) { call in
                            Text("→ \(call.name)(\(call.argumentsJSON))")
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(Color.regentTextMuted)
                        }
                    }
                }.padding(.vertical, RegentSpacing.xxxs)
            }
        }
    }
}
