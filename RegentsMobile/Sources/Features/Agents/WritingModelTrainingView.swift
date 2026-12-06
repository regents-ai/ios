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
    @FocusState private var editingHandle: Bool
    @State private var handle = ""
    @State private var requestIDs: [String: UUID] = [:]
    @State private var review: Review?
    @State private var orders: [WritingModelOrder] = []
    @State private var isRefreshing = false
    @State private var hasLoadedOrders = false
    @State private var reviewError: String?
    @State private var loadError: String?

    private struct Review: Equatable {
        let handle: String
        let requestID: UUID
    }

    var body: some View {
        Form {
            if isSignedIn {
                newOrder
                orderHistory
            } else {
                RegentSection {
                    Button("Sign in", action: showSignIn)
                } footer: {
                    Text("Sign in to request training and track your orders.")
                }
            }
        }
        .regentGroupedList(.glows)
        .navigationTitle("Train a writing model")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: isSignedIn) {
            if isSignedIn {
                await refresh()
            } else {
                orders = []
                requestIDs = [:]
                handle = ""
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
            TextField("X username", text: $handle, prompt: Text("@username"))
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($editingHandle)
                .submitLabel(.go)
                .onSubmit(beginReview)
                .onChange(of: handle) { _, _ in reviewError = nil }
                .disabled(review != nil)
                .accessibilityIdentifier("training-handle")
            Button(review == nil ? "Review account" : "Reviewing…", action: beginReview)
                .disabled(handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || review != nil || isRefreshing)
                .accessibilityIdentifier("training-review")
            if let reviewError {
                Text(reviewError).foregroundStyle(Color.regentError)
            }
        } header: {
            Text("X account")
        } footer: {
            Text("Use your own writing or examples you have permission to use. You’ll review the examples in Techtree before paying.")
        }
    }

    private var orderHistory: some View {
        RegentSection("Your training orders") {
            if let loadError {
                Text(loadError).foregroundStyle(Color.regentTextMuted)
                Button("Try again") { Task { await refresh() } }
                    .disabled(isRefreshing || review != nil)
            } else if orders.isEmpty {
                if hasLoadedOrders {
                    Text("No training orders yet.").foregroundStyle(Color.regentTextMuted)
                } else {
                    ProgressView("Loading orders…")
                }
            }
            ForEach(orders) { order in
                VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                    Text(verbatim: "@\(order.handle)").font(.regentDisplay(17, relativeTo: .headline)).lineLimit(1)
                    Text(status(for: order.stage))
                        .foregroundStyle(Color.regentTextMuted)
                        .accessibilityIdentifier("training-status")
                    if order.stage == .awaitingPayment {
                        if let quote = order.quote, quote.currency == "USD", quote.totalMinor > 0 {
                            TimelineView(.explicit([.distantPast, quote.expiresAt])) { _ in
                                checkout(for: order, quote: quote, now: .now)
                            }
                        } else {
                            Text("Pricing is unavailable. Pull to refresh.")
                                .foregroundStyle(Color.regentTextMuted)
                        }
                    } else if order.stage == .needsExamples {
                        if canOpenCheckout, service.verifiedWebsiteURL(for: order) != nil {
                            Button("Add writing examples") { openOrder(order) }
                                .accessibilityIdentifier("training-continue")
                        } else if !canOpenCheckout {
                            Text("Training setup is unavailable in your App Store region.")
                                .foregroundStyle(Color.regentTextMuted)
                        } else {
                            Text("Training setup is unavailable. Pull to refresh.")
                                .foregroundStyle(Color.regentTextMuted)
                        }
                    } else if order.stage == .ready, service.verifiedWebsiteURL(for: order) != nil {
                        Button("View results") { openOrder(order) }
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
            Text("This price expired. Review the account again for a new price.")
                .foregroundStyle(Color.regentTextMuted)
        } else {
            let amount = (Decimal(quote.totalMinor) / 100).formatted(.currency(code: quote.currency))
            LabeledContent("Total", value: amount)
            if canOpenCheckout, service.verifiedWebsiteURL(for: order) != nil {
                Button("Continue to checkout") {
                    if Date.now < quote.expiresAt { openOrder(order) }
                }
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
    }

    private func status(for stage: WritingModelOrder.Stage) -> String {
        switch stage {
        case .needsExamples: "Writing examples needed"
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
        if let normalized = WritingModelOrder.normalizedHandle(handle) {
            let id = requestIDs[normalized] ?? UUID()
            requestIDs[normalized] = id
            reviewError = nil
            review = Review(handle: normalized, requestID: id)
            editingHandle = false
        } else {
            reviewError = "Enter an X username, such as @username."
        }
    }

    private func create(_ submitted: Review) async {
        defer { if review == submitted { review = nil } }
        do {
            let order = try await service.create(handle: submitted.handle, requestID: submitted.requestID)
            try Task.checkCancellation()
            if review == submitted {
                requestIDs[submitted.handle] = nil
                orders.removeAll { $0.id == order.id }
                orders.insert(order, at: 0)
                handle = ""
            }
        } catch {
            if !Task.isCancelled, review == submitted {
                reviewError = orderError(error, fallback: "Couldn’t review this account. Try again.")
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
                loadError = orderError(error, fallback: "Couldn’t load training orders.")
            }
        }
    }

    private func orderError(_ error: any Error, fallback: String) -> String {
        switch error as? RegentsAPIError {
        case .unauthenticated:
            "Sign in again to view your training orders."
        case .http(status: 403, code: _, message: _):
            "Set up your Regents account on regents.sh, then try again."
        case .http(status: 429, code: _, message: _):
            "Too many requests. Try again in a moment."
        default:
            fallback
        }
    }
}
