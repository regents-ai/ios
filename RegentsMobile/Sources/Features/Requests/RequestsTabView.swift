import RegentsCore
import SwiftUI

struct RequestsTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationRouter.self) private var router
    @Environment(WalletStore.self) private var wallet

    private var waitingRequests: [MobilePaymentRequest] { wallet.paymentRequests.filter { $0.status == .waiting } }
    private var resolvedRequests: [MobilePaymentRequest] { wallet.paymentRequests.filter { $0.status != .waiting } }

    var body: some View {
        NavigationStack {
            Group {
                if !wallet.isSignedIn {
                    emptyScrollState(title: "Payment requests", detail: "Sign in to review Base USDC requests. Each payment needs your signature.", actionTitle: "Sign In") { router.present(.signIn) }
                } else if wallet.paymentRequests.isEmpty && !model.networkMonitor.posture.isOnline {
                    emptyScrollState(title: "You’re offline", detail: "Reconnect to check for new Base USDC payment requests from your paired agents.", actionTitle: "Open Chat") { router.selectedTab = .chat }
                } else if wallet.paymentRequests.isEmpty && wallet.requestsLoadState == .loaded {
                    emptyScrollState(title: "You’re all caught up", detail: "When a paired agent requests USDC, you’ll see the amount and recipient here.", actionTitle: "View Agents") { router.selectedTab = .agents }
                } else {
                    List {
                        if !model.networkMonitor.posture.isOnline || model.networkMonitor.posture.isConstrained {
                            RegentConnectionBanner(posture: model.networkMonitor.posture, lastSyncedAt: wallet.lastSyncedAt)
                                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                        }
                        if case .failed(let message) = wallet.requestsLoadState {
                            RegentEmptyState(title: "Couldn’t load requests", detail: message, actionTitle: "Retry") { Task { await wallet.refreshPaymentRequests() } }
                                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                        } else if wallet.paymentRequests.isEmpty {
                            ProgressView("Loading requests…").listRowBackground(Color.clear)
                        }
                        requestSection("Waiting for Your Signature", items: waitingRequests)
                        requestSection("History", items: resolvedRequests)
                    }
                    .listStyle(.plain).regentGroupedList(.glows)
                    .refreshable {
                        guard router.allowsLiveActions else { return }
                        guard model.networkMonitor.posture.isOnline else {
                            router.showToast("You’re offline. Showing saved requests.")
                            return
                        }
                        if wallet.needsLiveSessionRestore {
                            await wallet.restoreSessionIfConfigured()
                        } else {
                            await wallet.refreshPaymentRequests()
                        }
                    }
                }
            }
            .navigationTitle("Requests").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    RegentHelpButton(topic: .requests)
                }
            }
            .task(id: router.deepLinkedPaymentRequestID) {
                guard let newID = router.deepLinkedPaymentRequestID else { return }
                await FirstFrameCommitGate.waitForNextFrame()
                if let found = wallet.paymentRequests.first(where: { $0.id == newID }) { router.present(.paymentRequest(found)); router.deepLinkedPaymentRequestID = nil }
            }
            .onChange(of: wallet.paymentRequests) { _, updated in
                guard let targetID = router.deepLinkedPaymentRequestID, let found = updated.first(where: { $0.id == targetID }) else { return }
                router.present(.paymentRequest(found)); router.deepLinkedPaymentRequestID = nil
            }
        }
    }

    private func emptyScrollState(title: String, detail: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        ScrollView { RegentEmptyState(title: title, detail: detail, actionTitle: actionTitle, action: action).padding(RegentSpacing.md) }
            .defaultScrollAnchor(.center, for: .alignment).regentBackdrop(.field)
    }

    @ViewBuilder
    private func requestSection(_ title: String, items: [MobilePaymentRequest]) -> some View {
        if !items.isEmpty {
            RegentSection(title) {
                ForEach(items) { request in
                    Button { router.present(.paymentRequest(request)) } label: { PaymentRequestRow(request: request).equatable() }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .accessibilityHint("Opens the amount, recipient, and payment details.")
                        .listRowInsets(RegentListInsets.standard)
                }
            }.unboxed()
        }
    }
}

private struct PaymentRequestRow: View, Equatable {
    let request: MobilePaymentRequest
    nonisolated static func == (lhs: PaymentRequestRow, rhs: PaymentRequestRow) -> Bool { lhs.request == rhs.request }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    private var statusColor: Color { switch request.status { case .waiting: .regentWarning; case .paid: .regentSuccess; case .declined: .regentTextMuted } }

    var body: some View {
        RegentAdaptiveRow(alignment: .top, horizontalSpacing: RegentSpacing.md, verticalSpacing: RegentSpacing.sm) {
            VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                Text(request.agentName).font(.regentDisplay(17, relativeTo: .headline)).lineLimit(2)
                if !request.note.isEmpty { Text(request.note).font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.regentTextMuted) }
            }
        } trailing: {
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: RegentSpacing.xs) {
                Text("$\(request.amount) USDC").font(.regentNumeral(request.status == .waiting ? 22 : 17, relativeTo: .headline)).monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText()).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: RegentSpacing.xxs) {
                    Image(systemName: request.status == .waiting ? "clock" : (request.status == .paid ? "checkmark" : "minus")).accessibilityHidden(true)
                    Text(request.status.label)
                }.font(.regentDisplay(12, relativeTo: .caption)).foregroundStyle(statusColor)
                    .padding(.horizontal, RegentSpacing.compact).padding(.vertical, RegentSpacing.xxs).background(Color.regentTintFill(statusColor), in: Capsule())
            }
        }
        .padding(.vertical, RegentSpacing.content).foregroundStyle(.regentText).accessibilityElement(children: .combine)
    }
}
