import RegentsCore
import SwiftUI

struct RequestsTabView: View {
    @Bindable var model: AppModel
    @State private var selectedRequest: MobilePaymentRequest?

    private var waitingRequests: [MobilePaymentRequest] {
        model.paymentRequests.filter { $0.status == .waiting }
    }

    private var resolvedRequests: [MobilePaymentRequest] {
        model.paymentRequests.filter { $0.status != .waiting }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !model.isSignedIn {
                    VStack(spacing: 16) {
                        ContentUnavailableView(
                            "Sign In for Payment Requests",
                            systemImage: "bell.badge",
                            description: Text("Paired Regents agents request Base USDC here. Every transfer requires your explicit phone signature.")
                        )
                        Button("Sign In") { model.showingSignInSheet = true }
                            .buttonStyle(RegentPrimaryButtonStyle())
                            .padding(.horizontal, 24)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.regentBg)
                } else if model.paymentRequests.isEmpty && !model.isRefreshingRequests {
                    ContentUnavailableView(
                        "No Payment Requests",
                        systemImage: "checkmark.circle",
                        description: Text("When a paired agent asks for Base USDC, it appears here for human review and signing.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.regentBg)
                } else {
                    List {
                        if !waitingRequests.isEmpty {
                            Section("Waiting for Your Signature") {
                                ForEach(waitingRequests) { request in
                                    Button {
                                        selectedRequest = request
                                    } label: {
                                        PaymentRequestRow(request: request)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if !resolvedRequests.isEmpty {
                            Section("History") {
                                ForEach(resolvedRequests) { request in
                                    Button {
                                        selectedRequest = request
                                    } label: {
                                        PaymentRequestRow(request: request)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(Color.regentBg)
                    .refreshable {
                        await model.refreshPaymentRequests()
                    }
                }
            }
            .navigationTitle("Requests")
            .sheet(item: $selectedRequest) { request in
                PaymentRequestDetailSheet(model: model, request: request)
            }
            .onChange(of: model.deepLinkedPaymentRequestID) { _, newID in
                guard let newID else { return }
                if let found = model.paymentRequests.first(where: { $0.id == newID }) {
                    selectedRequest = found
                    model.deepLinkedPaymentRequestID = nil
                }
            }
            .onChange(of: model.paymentRequests) { _, updated in
                guard let targetID = model.deepLinkedPaymentRequestID,
                      let found = updated.first(where: { $0.id == targetID })
                else { return }
                selectedRequest = found
                model.deepLinkedPaymentRequestID = nil
            }
        }
    }
}

private struct PaymentRequestRow: View {
    let request: MobilePaymentRequest

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(request.agentName)
                        .font(.regentSemiBold(15))
                        .foregroundStyle(Color.regentText)
                    Text(request.status.label)
                        .font(.regentMono(10, relativeTo: .caption2))
                        .foregroundStyle(statusColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(statusColor.opacity(0.14))
                        .clipShape(Capsule())
                }
                if !request.note.isEmpty {
                    Text(request.note)
                        .font(.regentBody(13))
                        .foregroundStyle(Color.regentTextMuted)
                        .lineLimit(2)
                }
            }
            Spacer()
            Text("$\(request.amount)")
                .font(.regentSemiBold(16))
                .foregroundStyle(Color.regentText)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var statusColor: Color {
        switch request.status {
        case .waiting: .regentWarning
        case .paid: .regentSuccess
        case .declined: .regentTextMuted
        }
    }
}

private struct PaymentRequestDetailSheet: View {
    @Bindable var model: AppModel
    let request: MobilePaymentRequest
    @Environment(\.dismiss) private var dismiss

    @State private var isWorking = false
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("$\(request.amount) USDC")
                            .font(.regentDisplay(34, relativeTo: .largeTitle))
                            .foregroundStyle(Color.regentText)
                        Text("Requested by \(request.agentName) · Base Mainnet")
                            .font(.regentBody(14))
                            .foregroundStyle(Color.regentTextMuted)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        detailRow("Status", value: request.status.label)
                        Divider().overlay(Color.regentBorder.opacity(0.5))
                        detailRow("Recipient", value: request.to, mono: true)
                        Divider().overlay(Color.regentBorder.opacity(0.5))
                        detailRow("Agent Wallet", value: request.agentWallet, mono: true)
                        if !request.note.isEmpty {
                            Divider().overlay(Color.regentBorder.opacity(0.5))
                            detailRow("Note", value: request.note)
                        }
                        if let txHash = request.txHash {
                            Divider().overlay(Color.regentBorder.opacity(0.5))
                            detailRow("Transaction", value: txHash, mono: true)
                        }
                    }
                    .regentCard()

                    if let localError {
                        Text(localError)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentError)
                    }

                    if request.status == .waiting {
                        VStack(spacing: 10) {
                            Button {
                                Task { await approveAndPay() }
                            } label: {
                                if isWorking {
                                    ProgressView().tint(Color.regentOnAccent)
                                } else {
                                    Text("Sign & Pay $\(request.amount) USDC")
                                }
                            }
                            .buttonStyle(RegentPrimaryButtonStyle())
                            .disabled(isWorking)

                            Button("Decline Request") {
                                Task { await decline() }
                            }
                            .buttonStyle(RegentSecondaryButtonStyle())
                            .disabled(isWorking)
                        }
                    }
                }
                .padding(20)
            }
            .background(Color.regentBg)
            .navigationTitle("Payment Request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func detailRow(_ label: String, value: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.regentMedium(12, relativeTo: .caption))
                .foregroundStyle(Color.regentTextMuted)
            Text(value)
                .font(mono ? .regentMono(12, relativeTo: .caption) : .regentBody(14))
                .foregroundStyle(Color.regentText)
                .textSelection(.enabled)
        }
    }

    private func approveAndPay() async {
        localError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await model.payPaymentRequest(request)
            dismiss()
        } catch {
            localError = error.localizedDescription
        }
    }

    private func decline() async {
        localError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.declinePaymentRequest(id: request.id)
            dismiss()
        } catch {
            localError = error.localizedDescription
        }
    }
}
