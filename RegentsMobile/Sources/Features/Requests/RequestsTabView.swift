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
                    .regentBackdrop(.field)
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
                    .regentBackdrop(.field)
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
                                    .listRowInsets(RegentListInsets.standard)
                                }
                            }
                            .unboxed()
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
                                    .listRowInsets(RegentListInsets.standard)
                                }
                            }
                            .unboxed()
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
            .task(id: model.deepLinkedPaymentRequestID) {
                guard let newID = model.deepLinkedPaymentRequestID else { return }
                await FirstFrameCommitGate.waitForNextFrame()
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
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.sm))
            : AnyLayout(HStackLayout(alignment: .top, spacing: RegentSpacing.md))
        layout {
            VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                Text(request.agentName)
                    .font(.regentDisplay(17, relativeTo: .headline))
                    .lineLimit(2)
                if !request.note.isEmpty {
                    Text(request.note)
                        .font(.regentBody(14, relativeTo: .subheadline))
                        .foregroundStyle(Color.regentTextMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: stacked ? .leading : .trailing, spacing: RegentSpacing.xs) {
                amount
                status
            }
        }
        .padding(.vertical, RegentSpacing.content)
        .foregroundStyle(.regentText)
        .accessibilityElement(children: .combine)
    }

    private var amount: some View {
        Text("$\(request.amount) USDC")
            .font(.regentNumeral(request.status == .waiting ? 22 : 17, relativeTo: .headline))
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText())
            .fixedSize(horizontal: false, vertical: true)
    }

    private var status: some View {
        // A list row would give a Label its wide icon column and move the row's hairline to the chip.
        HStack(spacing: RegentSpacing.xxs) {
            Image(systemName: request.status == .waiting ? "clock" : (request.status == .paid ? "checkmark" : "minus"))
                .accessibilityHidden(true)
            Text(request.status.label)
        }
            .font(.regentDisplay(12, relativeTo: .caption))
            .foregroundStyle(statusColor)
            .padding(.horizontal, RegentSpacing.compact)
            .padding(.vertical, RegentSpacing.xxs)
            .background(Color.regentTintFill(statusColor), in: Capsule())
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
    @State private var signPhase: RegentSlideToSignControl.Phase = .ready
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                    VStack(spacing: RegentSpacing.sm) {
                        Label("Base Mainnet", systemImage: "shield.lefthalf.filled")
                            .regentEyebrowStyle(14)
                        HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.xs) {
                            Text("$\(request.amount)")
                                .font(.regentNumeral(64, relativeTo: .largeTitle))
                                .monospacedDigit()
                                .contentTransition(reduceMotion ? .identity : .numericText())
                                .lineLimit(1)
                                .minimumScaleFactor(0.3)
                            Text("USDC")
                                .font(.regentNumeral(20, relativeTo: .title3))
                                .fixedSize()
                        }
                        .foregroundStyle(.regentAccent)
                        .accessibilityElement(children: .combine)
                        Text("Requested by \(request.agentName)")
                            .font(.regentBody(14))
                            .foregroundStyle(Color.regentTextMuted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, RegentSpacing.md)
                    .staggeredEntrance(0)

                    RegentHairlines {
                        RegentFactRow("Status", value: request.status.label)
                        RegentFactRow("Recipient", value: request.to, mono: true)
                        RegentFactRow("Agent Wallet", value: request.agentWallet, mono: true)
                        if !request.note.isEmpty {
                            RegentFactRow("Note", value: request.note)
                        }
                        if let txHash = request.txHash {
                            RegentFactRow("Transaction", value: txHash, mono: true)
                        }
                    }

                    if let localError {
                        Text(localError)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentError)
                    }

                    if request.status == .waiting {
                        VStack(spacing: RegentSpacing.sm) {
                            RegentSlideToSignControl(
                                label: "Slide to Pay $\(request.amount) USDC",
                                biometricEnabled: model.requireBiometricForSigning,
                                isDisabled: isWorking || !model.allowsLiveActions,
                                phase: signPhase
                            ) {
                                Task { await approveAndPay() }
                            }

                            Button("Decline Request") {
                                Task { await decline() }
                            }
                            .buttonStyle(RegentSecondaryButtonStyle())
                            .disabled(isWorking || signPhase != .ready || !model.allowsLiveActions)
                        }
                    }
                }
                .padding(RegentSpacing.stack)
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
        .overlay { RegentSettlementBurstView(active: signPhase == .confirmed) }
        .regentSheet()
    }

    private func approveAndPay() async {
        localError = nil
        isWorking = true
        signPhase = .signing
        do {
            try await RegentBiometricGate.authorize(
                reason: "Sign and pay $\(request.amount) USDC to \(request.agentName)",
                required: model.requireBiometricForSigning
            )
            _ = try await model.payPaymentRequest(request)
            signPhase = .confirmed
            onPaid()
            try? await Task.sleep(for: .milliseconds(550))
            dismiss()
        } catch {
            signPhase = .ready
            isWorking = false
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
