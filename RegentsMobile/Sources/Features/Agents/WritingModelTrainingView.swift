import Foundation
import RegentsCore
import SwiftUI

struct WritingModelTrainingView: View {
    let service: WritingModelOrders
    let showSignIn: () -> Void
    let isSignedIn: Bool
    let canOpenCheckout: Bool
    let openOrder: (WritingModelOrder) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var requestID: UUID?
    @State private var review: UUID?
    @State private var orders: [WritingModelOrder] = []
    @State private var isRefreshing = false
    @State private var hasLoadedOrders = false
    @State private var reviewError: String?
    @State private var loadError: (any Error)?

    var body: some View {
        Form {
            if isSignedIn {
                if canOpenCheckout, !hasCurrentOrder(at: .now) {
                    newOrder
                }
                orderHistory
            } else {
                RegentSection {
                    Button("Sign in", action: showSignIn)
                } footer: {
                    Text("Sign in to get Tweet Writer and track your orders.")
                }
            }
        }
        .regentGroupedList(.glows)
        .navigationTitle("Tweet Writer")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: isSignedIn) {
            if isSignedIn {
                await refresh()
            } else {
                orders = []
                requestID = nil
                review = nil
                reviewError = nil
                loadError = nil
                hasLoadedOrders = false
            }
        }
        .task(id: review) {
            if let review, isSignedIn { await create(review) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, isSignedIn {
                Task { await refresh() }
            }
        }
        .refreshable {
            if isSignedIn { await refresh() }
        }
    }

    private var newOrder: some View {
        RegentSection {
            Button(review == nil ? "Review price" : "Reviewing…", action: beginReview)
                .disabled(review != nil || isRefreshing || loadError != nil)
                .accessibilityIdentifier("training-review")
            if let reviewError {
                Text(reviewError).foregroundStyle(Color.regentError)
            }
        } footer: {
            Text("Draft X posts with a model you can download from your Regents account.")
        }
    }

    private var orderHistory: some View {
        RegentSection("Your orders") {
            if let loadError {
                Text(orderError(loadError, fallback: "Couldn’t load writing orders."))
                    .foregroundStyle(Color.regentTextMuted)
                if case .http(status: 403, code: _, message: _) = loadError as? RegentsAPIError {
                    Link("Set up your account", destination: service.accountOrdersURL)
                }
                Button("Try again") { Task { await refresh() } }
                    .disabled(isRefreshing || review != nil)
            } else if orders.isEmpty {
                if hasLoadedOrders {
                    Text("No writing orders yet.").foregroundStyle(Color.regentTextMuted)
                } else {
                    ProgressView("Loading orders…")
                }
            }
            ForEach(orders) { order in
                VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                    if order.product == WritingModelOrder.tweetWriterProduct {
                        Text("Tweet Writer").font(.regentDisplay(17, relativeTo: .headline)).lineLimit(1)
                    } else if let handle = order.handle {
                        Text(verbatim: "@\(handle)").font(.regentDisplay(17, relativeTo: .headline)).lineLimit(1)
                    } else {
                        Text("Writing model").font(.regentDisplay(17, relativeTo: .headline)).lineLimit(1)
                    }
                    Text(status(for: order.stage))
                        .foregroundStyle(Color.regentTextMuted)
                        .accessibilityIdentifier("training-status")
                    if order.stage == .choosePayment {
                        checkoutLink(for: order)
                    } else if order.stage == .awaitingPayment {
                        if let quote = order.quote, quote.currency == "USD", quote.totalMinor > 0 {
                            TimelineView(.explicit([.distantPast, quote.expiresAt])) { _ in
                                checkout(for: order, quote: quote, now: .now)
                            }
                        } else {
                            Text("Pricing is unavailable. Pull to refresh.")
                                .foregroundStyle(Color.regentTextMuted)
                        }
                    } else if order.stage == .needsExamples, canOpenCheckout,
                              service.verifiedWebsiteURL(for: order) != nil {
                        Button("Add writing examples") { openOrder(order) }
                            .accessibilityIdentifier("training-continue")
                    } else if order.stage == .ready, service.verifiedWebsiteURL(for: order) != nil {
                        let sharedProduct = order.product == WritingModelOrder.tweetWriterProduct
                        if sharedProduct {
                            Text("Open this order on your Mac to download the model for Cloak.")
                                .foregroundStyle(.secondary)
                        }
                        Button(sharedProduct ? "View order" : "View results") { openOrder(order) }
                            .accessibilityHint("Opens your private Techtree order in your browser.")
                            .accessibilityIdentifier("training-continue")
                    }
                }
                .padding(.vertical, RegentSpacing.xxs)
            }
            if loadError == nil, !orders.isEmpty {
                Button("Refresh status") { Task { await refresh() } }
                    .disabled(isRefreshing || review != nil)
                    .accessibilityIdentifier("training-refresh")
            }
        }
    }

    @ViewBuilder
    private func checkout(for order: WritingModelOrder, quote: WritingModelOrder.Quote, now: Date) -> some View {
        if now >= quote.expiresAt {
<<<<<<< HEAD
            Text("This price expired. Review the price again.")
                .foregroundStyle(Color.regentTextMuted)
=======
            Text("This price expired. Refresh to review a new price.")
                .foregroundStyle(.secondary)
>>>>>>> 2da2a50 (Allow a new quote after checkout cancellation)
        } else {
            let amount = (Decimal(quote.totalMinor) / 100).formatted(.currency(code: quote.currency))
            LabeledContent("Total", value: amount)
            checkoutLink(for: order)
        }
    }

    @ViewBuilder
    private func checkoutLink(for order: WritingModelOrder) -> some View {
        if canOpenCheckout, service.verifiedWebsiteURL(for: order) != nil {
            Button("Continue to checkout") { openOrder(order) }
                .accessibilityHint("Opens Techtree checkout in your browser.")
                .accessibilityIdentifier("training-continue")
        } else if !canOpenCheckout {
            Text("Checkout is unavailable in your App Store region.")
                .foregroundStyle(Color.regentTextMuted)
        } else {
            Text("Checkout is unavailable. Pull to refresh.")
                .foregroundStyle(Color.regentTextMuted)
        }
    }

    private func hasCurrentOrder(at time: Date) -> Bool {
        orders.contains { order in
            guard order.product == WritingModelOrder.tweetWriterProduct else { return false }
            switch order.stage {
            case .awaitingPayment:
                return (order.quote?.expiresAt ?? .distantFuture) > time
            case .expired, .failed, .refunded, .unavailable:
                return false
            default:
                return true
            }
        }
    }

    private func status(for stage: WritingModelOrder.Stage) -> String {
        switch stage {
        case .needsExamples: "Writing examples needed"
        case .preparingRelease: "Preparing the model"
        case .choosePayment: "Choose a payment method"
        case .awaitingPayment: "Ready for checkout"
        case .paymentPending: "Waiting for payment confirmation"
        case .queued: "Paid · Waiting to start"
        case .training: "Training"
        case .evaluating: "Evaluating results"
        case .ready: "Results ready"
        case .failed: "Training couldn’t finish"
        case .refunded: "Refunded"
        case .expired: "Price expired"
        case .unavailable: "Status unavailable"
        }
    }

    private func beginReview() {
        if review != nil || isRefreshing { return }
        let id = requestID ?? UUID()
        requestID = id
        reviewError = nil
        review = id
    }

    private func create(_ submitted: UUID) async {
        defer { if review == submitted { review = nil } }
        do {
            let order = try await service.create(requestID: submitted)
            try Task.checkCancellation()
            if review == submitted {
                requestID = nil
                orders.removeAll { $0.id == order.id }
                orders.insert(order, at: 0)
            }
        } catch {
            if !Task.isCancelled, review == submitted {
                reviewError = orderError(error, fallback: "Couldn’t load the price. Try again.")
            }
        }
    }

    private func refresh() async {
        if isRefreshing || review != nil { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let updatedOrders = try await service.list()
            try Task.checkCancellation()
            orders = updatedOrders
            loadError = nil
            hasLoadedOrders = true
        } catch {
            if !Task.isCancelled {
                loadError = error
            }
        }
    }

    private func orderError(_ error: any Error, fallback: String) -> String {
        switch error as? RegentsAPIError {
        case .unauthenticated:
            "Sign in again to view your training orders."
        case .http(status: 403, code: _, message: _):
            "Set up your Regents account, then try again."
        case .http(status: 429, code: _, message: _):
            "Too many requests. Try again in a moment."
        default:
            fallback
        }
    }
}
