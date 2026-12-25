import Vision
import ImageIO
import Foundation

// Usage:
//   otus-ocr <image_path> [languages]          -> plain text (backward compatible)
//   otus-ocr <image_path> [languages] --json   -> {"text":"...","lines":[{"text":"...","box":[x,y,w,h]}]}
// box 为归一化左上角原点坐标 [x, y, w, h]（0~1），可直接用于导出期敏感区自动打码。

let rawArgs = CommandLine.arguments.dropFirst()
let jsonMode = rawArgs.contains("--json")
let positional = rawArgs.filter { $0 != "--json" }

guard let imagePath = positional.first else {
    fputs("Usage: ocr <image_path> [languages] [--json]\n", stderr)
    exit(1)
}

let languages: [String] = positional.count > 1
    ? positional[1].components(separatedBy: ",")
    : ["zh-Hans", "en-US"]

guard let imageSource = CGImageSourceCreateWithURL(URL(fileURLWithPath: imagePath) as CFURL, nil),
      let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
    fputs("Error: Could not load image at \(imagePath)\n", stderr)
    exit(1)
}

let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.recognitionLanguages = languages
request.usesLanguageCorrection = true

let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
do {
    try handler.perform([request])
} catch {
    fputs("OCR error: \(error)\n", stderr)
    exit(1)
}

var lines: [[String: Any]] = []
var plainLines: [String] = []

for observation in request.results ?? [] {
    if let candidate = observation.topCandidates(1).first {
        let txt = candidate.string
        plainLines.append(txt)
        if jsonMode {
            // Vision 的 boundingBox 是左下角原点归一化坐标 → 转为左上角原点 [x, y, w, h]
            let bb = observation.boundingBox
            let topLeftY = max(0.0, min(1.0, 1.0 - bb.origin.y - bb.size.height))
            let box: [Double] = [
                (Double(bb.origin.x) * 10000.0).rounded() / 10000.0,
                (Double(topLeftY) * 10000.0).rounded() / 10000.0,
                (Double(bb.size.width) * 10000.0).rounded() / 10000.0,
                (Double(bb.size.height) * 10000.0).rounded() / 10000.0
            ]
            lines.append(["text": txt, "box": box])
        }
    }
}

if jsonMode {
    let payload: [String: Any] = [
        "text": plainLines.joined(separator: "\n"),
        "lines": lines
    ]
    if let data = try? JSONSerialization.data(withJSONObject: payload),
       let out = String(data: data, encoding: .utf8) {
        print(out)
    }
} else {
    print(plainLines.joined(separator: "\n"))
}
