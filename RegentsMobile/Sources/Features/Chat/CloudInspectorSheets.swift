import RegentsCore
import SwiftUI

/// Cloak-ported pre-send gate ("Review cloud request"):
/// lets the user inspect the exact shielded wire payload and alias map before anything leaves the iPhone.
struct CloudRequestReviewSheet: View {
    let prepared: PreparedCloudRequest
    let onSend: () -> Void
    let onCancel: () -> Void

    @State private var showAliasMap = false
    @State private var showWireMessages = false

    var body: some View {
        NavigationStack {
            List {
                RegentSection("Destination") {
                    LabeledContent("Provider", value: prepared.providerName)
                    LabeledContent("Model", value: prepared.modelName)
                    LabeledContent("Transport", value: prepared.transport)
                }

                RegentSection("Exact Outgoing Message") {
                    Text(prepared.outgoingText)
                        .font(.regentBody(14))
                        .foregroundStyle(Color.regentText)
                        .textSelection(.enabled)
                }

                RegentSection("Privacy Shield") {
                    HStack {
                        Image(systemName: prepared.replacementCount > 0 ? "checkmark.shield.fill" : "shield")
                            .foregroundStyle(prepared.replacementCount > 0 ? Color.regentSuccess : Color.regentTextMuted)
                        Text(prepared.replacementCount == 0
                             ? "No personal details replaced"
                             : "\(prepared.replacementCount) detail(s) shielded with reversible aliases")
                            .font(.regentMedium(14))
                    }

                    if !prepared.replacements.isEmpty {
                        DisclosureGroup("Local alias map (\(prepared.replacements.count))", isExpanded: $showAliasMap) {
                            ForEach(prepared.replacements) { item in
                                HStack {
                                    Text(item.alias)
                                        .font(.regentMono(12))
                                        .foregroundStyle(Color.regentAccent)
                                    Text("→")
                                        .foregroundStyle(Color.regentTextMuted)
                                    Text(item.original)
                                        .font(.regentBody(13))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }

                    Label(prepared.localContextExcludedNote, systemImage: "lock.iphone")
                        .font(.regentBody(12))
                        .foregroundStyle(Color.regentTextMuted)
                }

                RegentSection("Included Context") {
                    Text(prepared.priorTurnCount == 0
                         ? "No earlier messages included."
                         : "Includes \(prepared.priorTurnCount) earlier messages.")
                    if prepared.wireMessages.contains(where: { $0.role == "system" }) {
                        Text("Thread instructions are included.")
                            .font(.regentBody(13))
                    }

                    if prepared.wireMessages.count > 1 {
                        DisclosureGroup("Inspect all \(prepared.wireMessages.count) wire messages", isExpanded: $showWireMessages) {
                            ForEach(prepared.wireMessages) { msg in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(msg.role.uppercased())
                                        .font(.regentMono(10, relativeTo: .caption2))
                                        .foregroundStyle(Color.regentTextMuted)
                                    Text(msg.content)
                                        .font(.regentBody(12))
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }

                RegentSection {
                    Button("Send to \(prepared.providerName)") {
                        onSend()
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Review Cloud Request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .presentationBackground(Color.regentBg)
    }
}

/// Cloak-ported immutable post-send receipt inspector ("What Regents Sent").
struct SentCloudReceiptSheet: View {
    let receipt: SentCloudReceipt
    @Environment(\.dismiss) private var dismiss
    @State private var showAliasMap = false
    @State private var showWireMessages = false

    var body: some View {
        NavigationStack {
            List {
                RegentSection("Request details") {
                    if !receipt.hasConfirmedTransmission {
                        Text("An earlier version recorded this request before checking whether it left your iPhone.")
                    }
                    LabeledContent("Provider", value: receipt.providerName)
                    LabeledContent("Model", value: receipt.modelName)
                    LabeledContent("Transport", value: receipt.transport)
                    LabeledContent(receipt.hasConfirmedTransmission ? "Sent At" : "Prepared At", value: receipt.sentAt.formatted(date: .abbreviated, time: .shortened))
                }

                RegentSection(receipt.hasConfirmedTransmission ? "Text sent" : "Prepared text") {
                    Text(receipt.outgoingText)
                        .font(.regentBody(14))
                        .textSelection(.enabled)
                }

                RegentSection("Privacy Shield & Restoration") {
                    LabeledContent("Shielded Details", value: "\(receipt.replacementCount)")
                    LabeledContent("Restored in Reply", value: "\(receipt.restoredPlaceholderCount)")
                    Label(receipt.localContextExcludedNote, systemImage: "lock.iphone")
                        .font(.regentBody(12))
                        .foregroundStyle(Color.regentTextMuted)

                    if !receipt.replacements.isEmpty {
                        DisclosureGroup("Local alias map (\(receipt.replacements.count))", isExpanded: $showAliasMap) {
                            ForEach(receipt.replacements) { item in
                                HStack {
                                    Text(item.alias)
                                        .font(.regentMono(12))
                                        .foregroundStyle(Color.regentAccent)
                                    Text("→")
                                        .foregroundStyle(Color.regentTextMuted)
                                    Text(item.original)
                                        .font(.regentBody(13))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }

                RegentSection(receipt.hasConfirmedTransmission ? "Sent messages (\(receipt.wireMessages.count))" : "Prepared messages (\(receipt.wireMessages.count))") {
                    DisclosureGroup("View messages", isExpanded: $showWireMessages) {
                        ForEach(receipt.wireMessages) { msg in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(msg.role.uppercased())
                                    .font(.regentMono(10, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                                Text(msg.content)
                                    .font(.regentBody(12))
                                    .textSelection(.enabled)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle(receipt.hasConfirmedTransmission ? "What Regents Sent" : "Earlier Cloud Request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .presentationBackground(Color.regentBg)
    }
}
