import RegentsCore
import SwiftUI

struct RequestsTabView: View {
    @Bindable var model: AppModel
    @State private var selectedRequest: MobilePaymentRequest?
    @State private var paidCount = 0
    @State private var declinedCount = 0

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
                    ScrollView {
                        RegentEmptyState(
                            title: "Payment requests",
                            detail: "Sign in to review Base USDC requests. Each payment needs your signature.",
                            actionTitle: "Sign In"
                        ) { model.showingSignInSheet = true }
                        .padding(RegentSpacing.md)
                    }
                    .defaultScrollAnchor(.center, for: .alignment)
                    .regentBackdrop(.field(.arcs))
                } else if model.paymentRequests.isEmpty && model.requestsLoadState == .loaded {
                    ScrollView {
                        RegentEmptyState(
                            title: "You’re all caught up",
                            detail: "When a paired agent requests USDC, you’ll see the amount and recipient here.",
                            actionTitle: "View Agents"
                        ) { model.selectedTab = .agents }
                        .padding(RegentSpacing.md)
                    }
                    .defaultScrollAnchor(.center, for: .alignment)
                    .regentBackdrop(.field(.arcs))
                } else {
                    List {
                        if case .failed(let message) = model.requestsLoadState {
                            RegentEmptyState(title: "Couldn’t load requests",
                                             detail: message, actionTitle: "Retry") {
                                Task { await model.refreshPaymentRequests() }
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        } else if model.paymentRequests.isEmpty {
                            ProgressView("Loading requests…")
                                .listRowBackground(Color.clear)
                        }
                        if !waitingRequests.isEmpty {
                            RegentSection("Waiting for Your Signature") {
                                ForEach(waitingRequests) { request in
                                    Button {
                                        selectedRequest = request
                                    } label: {
                                        PaymentRequestRow(request: request)
                                    }
                                    .buttonStyle(RegentPressScaleButtonStyle())
                                    .accessibilityHint("Opens the amount, recipient, and payment details.")
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                                }
                            }
                        }

                        if !resolvedRequests.isEmpty {
                            RegentSection("History") {
                                ForEach(resolvedRequests) { request in
                                    Button {
                                        selectedRequest = request
                                    } label: {
                                        PaymentRequestRow(request: request)
                                    }
                                    .buttonStyle(RegentPressScaleButtonStyle())
                                    .accessibilityHint("Opens the amount, recipient, and payment details.")
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .regentGroupedList(.glows)
                    .refreshable {
                        guard model.allowsLiveActions else { return }
                        await model.refreshPaymentRequests()
                    }
                }
            }
            .navigationTitle("Requests")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $selectedRequest) { request in
                PaymentRequestDetailSheet(
                    model: model, request: request,
                    onPaid: { paidCount += 1 }, onDeclined: { declinedCount += 1 }
                )
            }
            .sensoryFeedback(.success, trigger: paidCount)
            .sensoryFeedback(.selection, trigger: declinedCount)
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let waiting = request.status == .waiting
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.sm) {
                Text(request.agentName)
                    .font(.regentDisplay(17, relativeTo: .headline))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.regentTextMuted)
                    .accessibilityHidden(true)
            }
            if !request.note.isEmpty {
                Text(request.note)
                    .font(.regentBody(14, relativeTo: .subheadline))
                    .foregroundStyle(Color.regentTextMuted)
            }
            ViewThatFits(in: .horizontal) {
                HStack {
                    amount
                    Spacer(minLength: RegentSpacing.sm)
                    status
                }
                VStack(alignment: .leading, spacing: 6) {
                    amount
                    status
                }
            }
        }
        .foregroundStyle(Color.regentText)
        .regentCard()
        .overlay {
            if waiting {
                RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)
                    .strokeBorder(Color.regentWarning.opacity(0.5), lineWidth: 1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var amount: some View {
        Text("$\(request.amount) USDC")
            .font(request.status == .waiting ? .regentNumeral(28, relativeTo: .title2) : .regentDisplay(17, relativeTo: .headline))
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText())
            .fixedSize(horizontal: false, vertical: true)
    }

    private var status: some View {
        Label(request.status.label, systemImage: request.status == .waiting ? "clock" :
                (request.status == .paid ? "checkmark" : "minus"))
            .font(.regentDisplay(12, relativeTo: .caption))
            .foregroundStyle(statusColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(statusColor.opacity(0.11), in: Capsule())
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
    let onPaid: () -> Void
    let onDeclined: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var isWorking = false
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Base Mainnet", systemImage: "shield.lefthalf.filled")
                            .font(.regentDisplay(13, relativeTo: .caption))
                            .foregroundStyle(Color.regentAccent)
                        Text("$\(request.amount) USDC")
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .font(.regentNumeral(40, relativeTo: .largeTitle))
                            .foregroundStyle(Color.regentText)
                        Text("Requested by \(request.agentName)")
                            .font(.regentBody(14))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .regentCard()
                    .staggeredEntrance(0)

                    VStack(alignment: .leading, spacing: 10) {
                        detailRow("Status", value: request.status.label)
                        Rectangle().fill(Color.regentRule).frame(height: 1)
                        detailRow("Recipient", value: request.to, mono: true)
                        Rectangle().fill(Color.regentRule).frame(height: 1)
                        detailRow("Agent Wallet", value: request.agentWallet, mono: true)
                        if !request.note.isEmpty {
                            Rectangle().fill(Color.regentRule).frame(height: 1)
                            detailRow("Note", value: request.note)
                        }
                        if let txHash = request.txHash {
                            Rectangle().fill(Color.regentRule).frame(height: 1)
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
                                    ProgressView().tint(Color.regentOnChrome)
                                } else {
                                    Text("Sign & Pay $\(request.amount) USDC")
                                }
                            }
                            .buttonStyle(RegentPrimaryButtonStyle())
                            .disabled(isWorking || !model.allowsLiveActions)

                            Button("Decline Request") {
                                Task { await decline() }
                            }
                            .buttonStyle(RegentSecondaryButtonStyle())
                            .disabled(isWorking || !model.allowsLiveActions)
                        }
                    }
                }
                .padding(20)
            }
            .regentBackdrop(.glows)
            .navigationTitle("Payment Request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .regentSheet()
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
            onPaid()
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
            onDeclined()
            dismiss()
        } catch {
            localError = error.localizedDescription
        }
    }
}
