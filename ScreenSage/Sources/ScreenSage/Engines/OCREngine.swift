import Vision
import AppKit
import Foundation

enum OCRError: LocalizedError {
    case imageLoadFailed(String)
    case noTextFound

    var errorDescription: String? {
        switch self {
        case .imageLoadFailed(let path): return "无法加载图片: \(path)"
        case .noTextFound: return "未识别到文字"
        }
    }
}

enum OCREngine {
    /// OCR from file path
    static func recognize(filePath: String) async throws -> String {
        guard let image = NSImage(contentsOfFile: filePath) else {
            throw OCRError.imageLoadFailed(filePath)
        }
        return try await recognize(nsImage: image)
    }

    /// OCR from NSImage
    static func recognize(nsImage: NSImage) async throws -> String {
        guard let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw OCRError.imageLoadFailed("CGImage conversion failed")
        }
        return try await recognize(cgImage: cgImage)
    }

    /// OCR from CGImage
    static func recognize(cgImage: CGImage) async throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en"]
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        guard let observations = request.results,
              !observations.isEmpty else {
            throw OCRError.noTextFound
        }

        // Sort by reading order: top-to-bottom, left-to-right within same line
        let sorted = observations.sorted { a, b in
            let aY = a.boundingBox.origin.y + a.boundingBox.height
            let bY = b.boundingBox.origin.y + b.boundingBox.height
            if abs(aY - bY) > 0.01 { return aY > bY }
            return a.boundingBox.origin.x < b.boundingBox.origin.x
        }

        return sorted.compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }
}
