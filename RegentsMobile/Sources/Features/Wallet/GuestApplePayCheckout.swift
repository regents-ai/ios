import SwiftUI
import WebKit

struct GuestApplePayTerms: View {
    var body: some View {
        Text("By continuing, you agree to Coinbase’s [Guest Checkout Terms](https://www.coinbase.com/legal/guest-checkout/us), [User Agreement](https://www.coinbase.com/legal/user_agreement), and [Privacy Policy](https://www.coinbase.com/legal/privacy).")
            .font(.regentBody(13, relativeTo: .footnote))
            .foregroundStyle(Color.regentTextMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

enum GuestCheckoutOutcome: Sendable, Equatable {
    case completed
    case cancelled
    case failed
}

struct GuestApplePayCheckout: View {
    let url: URL
    let onClose: (GuestCheckoutOutcome) -> Void

    @State private var loading = true
    @State private var notice: String?
    @State private var didClose = false

    private func closeOnce(_ outcome: GuestCheckoutOutcome) {
        guard !didClose else { return }
        didClose = true
        onClose(outcome)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let notice {
                    ContentUnavailableView {
                        Label("Coinbase checkout", systemImage: "creditcard")
                    } description: {
                        Text(notice)
                    } actions: {
                        Button("Return to Wallet") { closeOnce(.failed) }
                    }
                } else if GuestCheckoutPage.isPaymentURL(url) {
                    GuestCheckoutPage(url: url, loading: $loading, notice: $notice, onClose: closeOnce)
                        .overlay(alignment: .top) {
                            if loading {
                                ProgressView("Opening Coinbase…")
                                    .padding().background(Color.regentScrim, in: Capsule())
                                    .allowsHitTesting(false)
                            }
                        }
                } else {
                    ContentUnavailableView("Checkout link unavailable", systemImage: "link",
                                           description: Text("Close checkout and refresh the purchase in Wallet Activity."))
                }
            }
            .navigationTitle("Coinbase checkout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Close") { closeOnce(notice == nil ? .cancelled : .failed) }
                    RegentHelpButton(topic: .funding)
                }
            }
        }
        .regentSheet()
    }
}

private struct GuestCheckoutPage: UIViewRepresentable {
    let url: URL
    @Binding var loading: Bool
    @Binding var notice: String?
    let onClose: (GuestCheckoutOutcome) -> Void

    static func isPaymentURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "pay.coinbase.com"
            && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    func makeCoordinator() -> Coordinator { Coordinator(page: self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: "cbOnramp")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.page = self
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "cbOnramp")
        webView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var page: GuestCheckoutPage

        init(page: GuestCheckoutPage) { self.page = page }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { page.loading = false }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            showLoadingError(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            showLoadingError(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            page.loading = false
            page.notice = "Checkout was interrupted. Return to Wallet Activity to check this purchase."
        }

        private func showLoadingError(_ error: Error) {
            page.loading = false
            if (error as NSError).code != NSURLErrorCancelled {
                page.notice = "Coinbase couldn’t load checkout. Return to Wallet Activity to check this purchase."
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let origin = message.frameInfo.securityOrigin
            guard message.name == "cbOnramp", origin.protocol == "https",
                  origin.host.lowercased() == "pay.coinbase.com", origin.port == 0 || origin.port == 443 else { return }
            let event: [String: Any]?
            if let string = message.body as? String {
                event = (try? JSONSerialization.jsonObject(with: Data(string.utf8))) as? [String: Any]
            } else {
                event = message.body as? [String: Any]
            }
            switch event?["eventName"] as? String {
            case "onramp_api.load_success": page.loading = false
            case "onramp_api.cancel": page.onClose(.cancelled)
            case "onramp_api.polling_success": page.onClose(.completed)
            case "onramp_api.commit_error", "onramp_api.polling_error":
                page.loading = false
                page.notice = "Coinbase couldn’t confirm the payment here. Check its status in Wallet Activity before trying again."
            case "onramp_api.load_error", "onramp_api.session_error":
                page.loading = false
                page.notice = "Coinbase couldn’t continue this checkout. Return to Wallet Activity for the latest status."
            default: break
            }
        }
    }
}
