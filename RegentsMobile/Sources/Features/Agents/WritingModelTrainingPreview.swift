#if DEBUG
import RegentsCore
import SwiftUI

struct WritingModelTrainingPreview: View {
    let canOpenCheckout: Bool
    @State private var store: PreviewWritingOrders
    @State private var page: WritingModelOrder?
    @State private var revision = 0

    init(canOpenCheckout: Bool) {
        self.canOpenCheckout = canOpenCheckout
        _store = State(initialValue: PreviewWritingOrders(showUnavailableCheckout: !canOpenCheckout))
    }

    var body: some View {
        WritingModelTrainingView(
            service: store.service,
            showSignIn: {},
            isSignedIn: true,
            canOpenCheckout: canOpenCheckout,
            openOrder: { order in page = order }
        )
        .id(revision)
        .sheet(item: $page) { order in
            NavigationStack {
                Form {
                    RegentSection {
                        Text("This preview uses sample data. No payment is taken.")
                    }
                    if order.stage == .needsExamples {
                        RegentSection("Writing examples") {
                            Text("Review selected examples from your own writing before approving the upload.")
                            Button("Approve sample examples") { advance(order, to: .awaitingPayment) }
                                .accessibilityIdentifier("training-preview-approve")
                        }
                    } else if order.stage == .awaitingPayment {
                        RegentSection("Payment methods") {
                            Button("Card or Stripe Link") { advance(order, to: .paymentPending) }
                                .accessibilityIdentifier("training-preview-card")
                            Button("USDC on Base") { advance(order, to: .paymentPending) }
                                .accessibilityIdentifier("training-preview-usdc")
                        }
                    } else if order.stage == .ready {
                        RegentSection("Result") {
                            Text("The writing adapter and evaluation are ready to download.")
                        }
                    }
                }
                .regentGroupedList(.plain)
                .navigationTitle("Techtree preview")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { page = nil }
                    }
                }
            }
            .presentationBackground(Color.regentBg)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await store.confirmPendingPayments()
                        revision += 1
                    }
                } label: {
                    Image(systemName: "checkmark.circle")
                }
                .accessibilityLabel("Simulate payment confirmation")
                .accessibilityIdentifier("training-preview-confirm")
            }
        }
    }

    private func advance(_ order: WritingModelOrder, to stage: WritingModelOrder.Stage) {
        Task {
            await store.change(order, to: stage)
            page = nil
            revision += 1
        }
    }
}

private actor PreviewWritingOrders {
    private var orders: [WritingModelOrder]

    init(showUnavailableCheckout: Bool) {
        orders = showUnavailableCheckout
            ? [Self.makeOrder(id: UUID(), handle: "studiopreview", stage: .awaitingPayment)]
            : []
    }

    nonisolated var service: WritingModelOrders {
        WritingModelOrders(
            list: { await self.orders },
            create: { handle, requestID in await self.create(handle: handle, id: requestID) }
        )
    }

    func change(_ order: WritingModelOrder, to stage: WritingModelOrder.Stage) {
        if let index = orders.firstIndex(where: { $0.id == order.id }) {
            orders[index] = Self.makeOrder(id: order.id, handle: order.handle, stage: stage)
        }
    }

    func confirmPendingPayments() {
        orders = orders.map { order in
            order.stage == .paymentPending
                ? Self.makeOrder(id: order.id, handle: order.handle, stage: .queued)
                : order
        }
    }

    private func create(handle: String, id: UUID) -> WritingModelOrder {
        if let order = orders.first(where: { $0.handle == handle }) { return order }
        let order = Self.makeOrder(id: id, handle: handle, stage: .needsExamples)
        orders.insert(order, at: 0)
        return order
    }

    private static func makeOrder(id: UUID, handle: String, stage: WritingModelOrder.Stage) -> WritingModelOrder {
        let quote: WritingModelOrder.Quote? = stage == .awaitingPayment
            ? .init(totalMinor: 1250, currency: "USD", expiresAt: .now.addingTimeInterval(900))
            : nil
        return WritingModelOrder(
            id: id, handle: handle, stage: stage, quote: quote,
            websiteURL: URL(string: "https://regents.sh/techtree/account/orders/\(id.uuidString.lowercased())")
        )
    }
}
#endif
