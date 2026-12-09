import Foundation
import ImageIO
import PDFKit
import RegentsCore
import UniformTypeIdentifiers
import Vision

enum LocalAttachmentError: Error, LocalizedError {
    case unreadableFile
    case fileTooLarge
    case binaryFile
    case emptyContent
    case unsupportedImage

    var errorDescription: String? {
        switch self {
        case .unreadableFile: "Could not read the selected file."
        case .fileTooLarge: "This file exceeds the 25 MB on-device attachment limit."
        case .binaryFile: "Binary files can't be extracted as plain text. Share a PDF, image, or UTF-8 text file."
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
    static let maxFileBytes = 25 * 1024 * 1024

    static func extractFromFile(at url: URL) async throws -> LocalAttachment {
        try Task.checkCancellation()
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        let resourceValues = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let byteCount = resourceValues?.fileSize ?? (attrs?[.size] as? Int) ?? 0
        if byteCount > maxFileBytes {
            throw LocalAttachmentError.fileTooLarge
        }

        let contentType = resourceValues?.contentType ?? UTType(filenameExtension: ext)
        if ext == "pdf" || contentType?.conforms(to: .pdf) == true {
            return try await Task.detached(priority: .userInitiated) {
                try extractPDF(at: url, byteCount: byteCount)
            }.value
        }

        let isImage = contentType?.conforms(to: .image) == true
            || ["png", "jpg", "jpeg", "heic", "heif", "webp", "tiff", "tif", "gif", "bmp", "avif", "jp2"].contains(ext)
            || isImageReadableByImageIO(at: url)

        if isImage {
            let data = try await Self.readFileOffMain(at: url, maxBytes: maxFileBytes)
            try Task.checkCancellation()
            return try await extractFromImageData(data, suggestedName: name)
        }

        let data: Data
        do {
            data = try await Self.readFileOffMain(at: url, maxBytes: maxFileBytes)
        } catch let error as LocalAttachmentError {
            throw error
        } catch {
            throw LocalAttachmentError.unreadableFile
        }
        try Task.checkCancellation()
        guard let rawText = decodeTextFileData(data) else {
            throw LocalAttachmentError.binaryFile
        }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LocalAttachmentError.emptyContent }
        return LocalAttachment(
            name: name,
            kind: .textFile,
            extractedText: String(trimmed.prefix(maxExtractedCharacters)),
            byteCount: data.count,
            coverageNotice: trimmed.count > maxExtractedCharacters ? "Only the first 16,000 characters are included." : nil
        )
    }

    static func extractFromImageData(_ data: Data, suggestedName: String = "Photo.png") async throws -> LocalAttachment {
        try Task.checkCancellation()
        guard data.count <= maxFileBytes else { throw LocalAttachmentError.fileTooLarge }
        let recognized = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw LocalAttachmentError.unsupportedImage
            }
            return try recognizeText(in: cgImage)
        }.value
        let trimmed = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LocalAttachmentError.emptyContent }
        return LocalAttachment(
            name: suggestedName,
            kind: .imageOCR,
            extractedText: String(trimmed.prefix(maxExtractedCharacters)),
            byteCount: data.count,
            coverageNotice: trimmed.count > maxExtractedCharacters ? "Only the first 16,000 characters are included." : nil
        )
    }

    private static func isImageReadableByImageIO(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private static func decodeTextFileData(_ data: Data) -> String? {
        if data.isEmpty { return "" }
        // Accept UTF-16 only with an explicit BOM.
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(after: data.startIndex)]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF) {
                return String(data: data, encoding: .utf16)
            }
        }
        // Reject raw binary payloads containing NUL bytes instead of emitting ISO-Latin-1 mojibake.
        if data.contains(0) {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    @concurrent
    private static func readFileOffMain(at url: URL, maxBytes: Int) async throws -> Data {
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        if data.count > maxBytes {
            throw LocalAttachmentError.fileTooLarge
        }
        return data
    }

    private static func extractPDF(at url: URL, byteCount: Int) throws -> LocalAttachment {
        guard let doc = PDFDocument(url: url) else { throw LocalAttachmentError.unreadableFile }
        var output = ""
        var remaining = maxExtractedCharacters
        var unreadable: [ClosedRange<Int>] = []
        var notice: [String] = []
        for index in 0 ..< doc.pageCount {
            try Task.checkCancellation()
            let number = index + 1
            let header = (output.isEmpty ? "" : "\n\n") + "--- Page \(number) ---\n"
            if remaining <= header.count {
                notice.append(number == doc.pageCount
                    ? "Page \(number) was omitted at the 16,000-character limit."
                    : "Pages \(number)–\(doc.pageCount) were omitted at the 16,000-character limit.")
                break
            }
            let text: String? = autoreleasepool {
                guard let page = doc.page(at: index) else { return nil }
                if let text = page.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    return text
                }
                guard let image = page.thumbnail(of: CGSize(width: 1400, height: 1800), for: .mediaBox).cgImage else { return nil }
                return try? recognizeText(in: image)
            }
            guard let text, !text.isEmpty else {
                if let previous = unreadable.last, previous.upperBound == number - 1 {
                    unreadable[unreadable.count - 1] = previous.lowerBound...number
                } else {
                    unreadable.append(number...number)
                }
                continue
            }
            remaining -= header.count
            output += header + text.prefix(remaining)
            if text.count > remaining {
                notice.append("Only part of page \(number) of \(doc.pageCount) is included at the 16,000-character limit.")
                if number < doc.pageCount { notice.append("Later pages were omitted.") }
                break
            }
            remaining -= text.count
        }
        guard !output.isEmpty else { throw LocalAttachmentError.emptyContent }
        if !unreadable.isEmpty {
            let numbers = unreadable.map { range in
                range.lowerBound == range.upperBound ? String(range.lowerBound) : "\(range.lowerBound)–\(range.upperBound)"
            }.joined(separator: ", ")
            notice.append("Pages without readable text: \(numbers).")
        }
        return LocalAttachment(
            name: url.lastPathComponent, kind: .pdf, extractedText: output, byteCount: byteCount,
            coverageNotice: notice.isEmpty ? nil : notice.joined(separator: " ")
        )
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
}
