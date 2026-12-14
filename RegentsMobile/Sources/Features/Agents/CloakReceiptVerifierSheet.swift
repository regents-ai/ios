import RegentsCore
import SwiftUI
import UIKit

/// 100% offline cryptographic verifier for Cloak Ed25519 execution receipts and CloudReceiptBundles.
struct CloakReceiptVerifierSheet: View {
    var initialReceiptJSON: String = ""

    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter

    @State private var receiptJSON: String = ""
    @State private var report: CloakReceiptVerificationReport?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextEditor(text: $receiptJSON)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .frame(minHeight: 140)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    HStack(spacing: RegentSpacing.sm) {
                        Button {
                            if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                                receiptJSON = clip
                                runVerification()
                            }
                        } label: {
                            Label("Paste JSON", systemImage: "doc.on.clipboard")
                                .font(.regentSemiBold(12, relativeTo: .caption))
                        }
                        .buttonStyle(.bordered)

                        Button {
                            receiptJSON = CloakOfflineReceiptVerifier.sampleSignedReceiptJSON()
                            runVerification()
                        } label: {
                            Label("Load Sample", systemImage: "checkmark.seal")
                                .font(.regentSemiBold(12, relativeTo: .caption))
                        }
                        .buttonStyle(.bordered)

                        Spacer(minLength: 0)

                        Button("Verify") {
                            runVerification()
                        }
                        .font(.regentSemiBold(13, relativeTo: .footnote))
                        .buttonStyle(.borderedProminent)
                        .tint(chapter.key)
                        .disabled(receiptJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text("Receipt or CloudReceiptBundle JSON").regentEyebrowStyle(12)
                } footer: {
                    Text("Verifies Ed25519 signatures, SHA-256 payload digests, and secret-redaction guarantees 100% offline on this iPhone with zero network requests.")
                }

                if let report {
                    Section {
                        HStack(spacing: RegentSpacing.sm) {
                            Image(systemName: report.isVerified ? "checkmark.seal.fill" : "xmark.shield.fill")
                                .font(.regentIconMedium)
                                .foregroundStyle(report.isVerified ? Color.regentSuccess : Color.regentError)
                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                Text(report.isVerified ? "Cryptographically Verified" : "Verification Failed")
                                    .font(.regentSemiBold(15, relativeTo: .callout))
                                    .foregroundStyle(report.isVerified ? Color.regentSuccess : Color.regentError)
                                Text(report.formatLabel)
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                            }
                        }

                        RegentHairlines {
                            RegentFactRow("Ed25519 signature", value: report.signatureVerified ? "Valid" : "Invalid / Missing", mono: true)
                            RegentFactRow("SHA-256 digest", value: report.digestVerified ? "Matches payload" : "Mismatch / Unverified", mono: true)
                            RegentFactRow("Redaction check", value: report.redactionClean ? "Clean" : "Leak detected", mono: true)
                            if let op = report.opId { RegentFactRow("Operation", value: op, mono: true) }
                            if let keyId = report.signerKeyId { RegentFactRow("Signer key ID", value: keyId, mono: true) }
                            if let epoch = report.policyEpoch { RegentFactRow("PolicyEpoch", value: "#\(epoch)", mono: true) }
                            if let digest = report.payloadDigest {
                                HStack {
                                    RegentFactRow("Digest", value: digest.count > 22 ? "\(digest.prefix(14))…\(digest.suffix(6))" : digest, mono: true)
                                    RegentCopyButton(digest, style: .icon)
                                        .accessibilityLabel("Copy verified receipt digest")
                                }
                            }
                            if let enclave = report.enclaveSummary { RegentFactRow("TEE / Enclave", value: enclave, mono: true) }
                            if let ts = report.recordedAt { RegentFactRow("Recorded", value: ts, mono: true) }
                        }
                        .textSelection(.enabled)

                        ForEach(report.issues, id: \.self) { issue in
                            Label(issue, systemImage: "exclamationmark.triangle.fill")
                                .font(.regentBody(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentError)
                        }
                    } header: {
                        Text("Offline verification result").regentEyebrowStyle(12)
                    }
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Receipt Verifier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                if receiptJSON.isEmpty && !initialReceiptJSON.isEmpty {
                    receiptJSON = initialReceiptJSON
                    runVerification()
                }
            }
        }
        .regentSheet(detents: [.large])
    }

    private func runVerification() {
        report = CloakOfflineReceiptVerifier.verify(jsonString: receiptJSON)
    }
}
