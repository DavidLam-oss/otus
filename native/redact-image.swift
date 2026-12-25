import Cocoa
import CoreImage
import ImageIO
import UniformTypeIdentifiers

// otus-redact-image：导出发布版配图（绝不改动本地原图）
// Usage:
//   otus-redact-image <inputPath> <outputPath> [--boxes '<json>'] [--crop '<json>'] [--blur-radius 18]
// --boxes: [{"x":0.1,"y":0.2,"w":0.3,"h":0.02}] (归一化左上角原点 0~1)
// --crop:  {"x":0,"y":0,"w":1200,"h":800}      (像素坐标，左上角原点)

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else {
    fputs("Usage: otus-redact-image <input> <output> [--boxes <json>] [--crop <json>] [--blur-radius <n>]\n", stderr)
    exit(1)
}

let inputPath = args[0]
let outputPath = args[1]
var boxesJson: String? = nil
var cropJson: String? = nil
var blurRadius: Double = 18.0

var i = 2
while i < args.count {
    if args[i] == "--boxes", i + 1 < args.count {
        boxesJson = args[i + 1]; i += 2
    } else if args[i] == "--crop", i + 1 < args.count {
        cropJson = args[i + 1]; i += 2
    } else if args[i] == "--blur-radius", i + 1 < args.count {
        blurRadius = Double(args[i + 1]) ?? 18.0; i += 2
    } else {
        i += 1
    }
}

guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: inputPath) as CFURL, nil),
      let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    fputs("Error: failed to load image \(inputPath)\n", stderr)
    exit(1)
}

let imgW = Double(cgImg.width)
let imgH = Double(cgImg.height)
let ciCtx = CIContext(options: nil)
var current = CIImage(cgImage: cgImg)

// 1. 按敏感框精准高斯模糊（不破坏画面其余文字清晰度）
if let bJson = boxesJson,
   let data = bJson.data(using: .utf8),
   let boxes = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
   !boxes.isEmpty {
    let blurredFull = current
        .clampedToExtent()
        .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
        .cropped(to: current.extent)

    for box in boxes {
        let bx = (box["x"] as? Double) ?? 0
        let by = (box["y"] as? Double) ?? 0
        let bw = (box["w"] as? Double) ?? 0
        let bh = (box["h"] as? Double) ?? 0
        if bw <= 0 || bh <= 0 { continue }

        // 稍微外扩 6px 防止密钥首尾字符露出
        let pad = 6.0
        let px = max(0, bx * imgW - pad)
        let pyTop = max(0, by * imgH - pad)
        let pw = min(imgW - px, bw * imgW + pad * 2)
        let ph = min(imgH - pyTop, bh * imgH + pad * 2)
        // CoreImage 坐标系原点在左下角
        let ciY = imgH - pyTop - ph
        let rect = CGRect(x: px, y: ciY, width: pw, height: ph)

        let patch = blurredFull.cropped(to: rect)
        current = patch.composited(over: current)
    }
}

// 2. 可选：按 window_bounds 无损裁窗
if let cJson = cropJson,
   let data = cJson.data(using: .utf8),
   let crop = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
   let cx = crop["x"] as? Double,
   let cyTop = crop["y"] as? Double,
   let cw = crop["w"] as? Double,
   let ch = crop["h"] as? Double,
   cw > 0, ch > 0 {
    let ciY = max(0, imgH - cyTop - ch)
    let cropRect = CGRect(x: max(0, cx), y: ciY, width: min(imgW - max(0, cx), cw), height: min(imgH - ciY, ch))
    current = current.cropped(to: cropRect)
}

guard let outCg = ciCtx.createCGImage(current, from: current.extent) else {
    fputs("Error: failed to render output image\n", stderr)
    exit(1)
}

let outUrl = URL(fileURLWithPath: outputPath) as CFURL
let ext = (outputPath as NSString).pathExtension.lowercased()
let utType: String
if ext == "jpg" || ext == "jpeg" {
    utType = UTType.jpeg.identifier
} else if ext == "heic" {
    utType = UTType.heic.identifier
} else {
    utType = UTType.png.identifier
}

guard let dest = CGImageDestinationCreateWithURL(outUrl, utType as CFString, 1, nil) else {
    fputs("Error: failed to create image destination\n", stderr)
    exit(1)
}
let opts: [CFString: Any] = ext == "png" ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.85]
CGImageDestinationAddImage(dest, outCg, opts as CFDictionary)
guard CGImageDestinationFinalize(dest) else {
    fputs("Error: failed to finalize output image\n", stderr)
    exit(1)
}
