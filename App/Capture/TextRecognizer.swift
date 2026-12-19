import AppKit
import Vision

/// On-device text and QR code recognition (Vision). Nothing leaves the Mac.
enum TextRecognizer {
    struct Result {
        var text: String
        /// Payloads of QR codes and other barcodes found in the image.
        var codes: [String]
        var isEmpty: Bool { text.isEmpty && codes.isEmpty }
    }

    /// Recognizes text in an image. `completion` runs on the main queue.
    static func recognize(_ image: CGImage, keepLineBreaks: Bool = Prefs.ocrKeepLineBreaks, completion: @escaping (Result) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let textRequest = VNRecognizeTextRequest()
            textRequest.recognitionLevel = .accurate
            textRequest.usesLanguageCorrection = true
            textRequest.automaticallyDetectsLanguage = true
            let barcodeRequest = VNDetectBarcodesRequest()
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try? handler.perform([textRequest, barcodeRequest])

            let observations = textRequest.results ?? []
            let text = layout(observations, keepLineBreaks: keepLineBreaks)
            var codes: [String] = []
            for code in barcodeRequest.results ?? [] {
                if let payload = code.payloadStringValue, !codes.contains(payload) { codes.append(payload) }
            }
            DispatchQueue.main.async { completion(Result(text: text, codes: codes)) }
        }
    }

    /// Orders lines top to bottom, joins pieces that sit on the same line, and keeps paragraph gaps.
    private static func layout(_ observations: [VNRecognizedTextObservation], keepLineBreaks: Bool) -> String {
        struct Line { var box: CGRect; var parts: [(x: CGFloat, text: String)] }
        let pieces: [(box: CGRect, text: String)] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return (observation.boundingBox, candidate.string)
        }
        // Vision boxes are normalized with the origin at the bottom-left.
        let sorted = pieces.sorted { $0.box.midY > $1.box.midY }
        var lines: [Line] = []
        for piece in sorted {
            if let index = lines.lastIndex(where: { abs($0.box.midY - piece.box.midY) < min($0.box.height, piece.box.height) * 0.5 }) {
                lines[index].parts.append((piece.box.minX, piece.text))
                lines[index].box = lines[index].box.union(piece.box)
            } else {
                lines.append(Line(box: piece.box, parts: [(piece.box.minX, piece.text)]))
            }
        }
        var output = ""
        var previous: Line?
        for line in lines {
            let text = line.parts.sorted { $0.x < $1.x }.map(\.text).joined(separator: " ")
            if let previous {
                if keepLineBreaks {
                    let gap = previous.box.minY - line.box.maxY
                    output += gap > line.box.height * 0.9 ? "\n\n" : "\n"
                } else {
                    output += " "
                }
            }
            output += text
            previous = line
        }
        return output
    }

    /// Recognizes text in an image and copies it, telling the user what happened.
    static func copyText(from image: CGImage) {
        recognize(image) { result in
            if result.isEmpty {
                Toast.error("No text found")
                return
            }
            if !result.text.isEmpty {
                Exporter.copy(text: result.text)
                let preview = result.text.replacingOccurrences(of: "\n", with: " ")
                Toast.show("Text copied", detail: String(preview.prefix(90)), symbol: "text.viewfinder")
            } else if let code = result.codes.first {
                Exporter.copy(text: code)
                if let url = URL(string: code), url.scheme?.hasPrefix("http") == true {
                    Toast.show("QR code link copied", detail: code + " · click to open", symbol: "qrcode", duration: 4) {
                        NSWorkspace.shared.open(url)
                    }
                } else {
                    Toast.show("QR code copied", detail: String(code.prefix(90)), symbol: "qrcode")
                }
            }
        }
    }
}
