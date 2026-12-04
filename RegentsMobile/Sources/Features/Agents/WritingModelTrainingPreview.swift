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
                    if order.stage == .choosePayment {
                        RegentSection("Payment methods") {
                            LabeledContent("Total", value: "$12.50")
                            Button("Card or Stripe Link") { advance(order, to: .paymentPending) }
                                .accessibilityIdentifier("training-preview-card")
                            Button("USDC on Base") { advance(order, to: .paymentPending) }
                                .accessibilityIdentifier("training-preview-usdc")
                            Button("Cancel sample order", role: .destructive) { advance(order, to: .unavailable) }
                                .accessibilityIdentifier("training-preview-cancel")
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
            .regentSheet()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await store.advanceOrder()
                        revision += 1
                    }
                } label: {
                    Image(systemName: "checkmark.circle")
                }
                .accessibilityLabel("Advance sample order")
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
            ? [Self.makeOrder(id: UUID(), stage: .choosePayment)]
            : []
    }

    nonisolated var service: WritingModelOrders {
        WritingModelOrders(
            list: { await self.orders },
            create: { requestID in await self.create(id: requestID) }
        )
    }

    func change(_ order: WritingModelOrder, to stage: WritingModelOrder.Stage) {
        if let index = orders.firstIndex(where: { $0.id == order.id }) {
            orders[index] = Self.makeOrder(id: order.id, stage: stage)
        }
    }

    func advanceOrder() {
        orders = orders.map { order in
            switch order.stage {
            case .paymentPending: Self.makeOrder(id: order.id, stage: .queued)
            case .queued: Self.makeOrder(id: order.id, stage: .ready)
            default: order
            }
        }
    }

    private func create(id: UUID) -> WritingModelOrder {
        if let order = orders.first(where: { $0.stage != .unavailable }) { return order }
        let order = Self.makeOrder(id: id, stage: .choosePayment)
        orders.insert(order, at: 0)
        return order
    }

    private static func makeOrder(id: UUID, stage: WritingModelOrder.Stage) -> WritingModelOrder {
        return WritingModelOrder(
            id: id, product: WritingModelOrder.tweetWriterProduct, stage: stage,
            websiteURL: URL(string: "https://regents.sh/techtree/account/orders/\(id.uuidString.lowercased())")
        )
    }
}
#endif
