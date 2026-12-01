import Foundation
import PDFKit
import RegentsCore
import UIKit
import Vision

enum LocalAttachmentError: Error, LocalizedError {
    case unreadableFile
    case emptyContent
    case unsupportedImage

    var errorDescription: String? {
        switch self {
        case .unreadableFile: "Could not read the selected file."
        case .emptyContent: "No readable text was found in this file or image."
        case .unsupportedImage: "Could not decode the selected image for on-device OCR."
        }
    }
}

/// 100% on-device document & image text extraction (0 network bytes).
/// Mirrors Cloak's Local Access attachment pipeline for PDFs, screenshots/photos (Vision OCR),
/// and code/Markdown/JSON files.
enum LocalDocumentExtractor {
    static let maxExtractedCharacters = 16_000

    static func extractFromFile(at url: URL) async throws -> LocalAttachment {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let byteCount = (attrs?[.size] as? Int) ?? 0

        if ext == "pdf" {
            let text = try extractPDFText(at: url)
            return LocalAttachment(name: name, kind: .pdf, extractedText: clamp(text), byteCount: byteCount)
        }

        if ["png", "jpg", "jpeg", "heic", "webp", "tiff"].contains(ext) {
            let data = try Data(contentsOf: url)
            return try await extractFromImageData(data, suggestedName: name)
        }

        guard let data = try? Data(contentsOf: url),
              let rawText = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else {
            throw LocalAttachmentError.unreadableFile
        }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LocalAttachmentError.emptyContent }
        return LocalAttachment(
            name: name,
            kind: .textFile,
            extractedText: clamp(trimmed),
            byteCount: data.count
        )
    }

    static func extractFromImageData(_ data: Data, suggestedName: String = "Photo.png") async throws -> LocalAttachment {
        guard let image = UIImage(data: data), let cgImage = image.cgImage else {
            throw LocalAttachmentError.unsupportedImage
        }
        let recognized = try await Task.detached(priority: .userInitiated) {
            try recognizeText(in: cgImage)
        }.value
        let trimmed = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LocalAttachmentError.emptyContent }
        return LocalAttachment(
            name: suggestedName,
            kind: .imageOCR,
            extractedText: clamp(trimmed),
            byteCount: data.count
        )
    }

    private static func extractPDFText(at url: URL) throws -> String {
        guard let doc = PDFDocument(url: url) else {
            throw LocalAttachmentError.unreadableFile
        }
        var pages: [String] = []
        let pageLimit = min(doc.pageCount, 40)
        for index in 0 ..< pageLimit {
            guard let page = doc.page(at: index) else { continue }
            let text = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty {
                pages.append("--- Page \(index + 1) ---\n\(text)")
            } else if let thumbnail = page.thumbnail(of: CGSize(width: 1400, height: 1800), for: .mediaBox).cgImage,
                      let ocr = try? recognizeText(in: thumbnail),
                      !ocr.isEmpty
            {
                pages.append("--- Page \(index + 1) (OCR) ---\n\(ocr)")
            }
            if pages.reduce(0, { $0 + $1.count }) >= maxExtractedCharacters {
                break
            }
        }
        let combined = pages.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combined.isEmpty else { throw LocalAttachmentError.emptyContent }
        return combined
    }

    private static func recognizeText(in cgImage: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }

    private static func clamp(_ text: String) -> String {
        guard text.count > maxExtractedCharacters else { return text }
        return String(text.prefix(maxExtractedCharacters)) + "\n\n[Truncated to fit on-device context window]"
    }
}
