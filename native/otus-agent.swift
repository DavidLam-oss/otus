import Cocoa
import Foundation
import ApplicationServices
import ScreenCaptureKit
import Vision
import ImageIO
import UniformTypeIdentifiers

// OtusAgent — 统一原生感知与捕获守护进程（Phase 2b）
//
// 设计原则：
//   1. 单一 .app Bundle（com.davidlin.otus.agent）统一承载输入监听、AX 上下文
//      （AXTitle + AXDocument + windowBounds）、ScreenCaptureKit 零拷贝全屏捕获、
//      内存 160×90 8×5 局部网格判重、硬件 HEIC 编码、内存直通 Vision OCR 与浏览器 AppleScript；
//   2. 彻底消除多进程内存碎片、execSync 磁盘多轮编解码与运行期动态重编导致的 TCC 掉权限；
//   3. 与 Node 侧通过单一双向 NDJSON (stdin/stdout) 异步通信。

setbuf(stdout, nil)

let stdoutLock = NSLock()
func emitJSON(_ obj: [String: Any]) {
    stdoutLock.lock()
    defer { stdoutLock.unlock() }
    if let data = try? JSONSerialization.data(withJSONObject: obj),
       let line = String(data: data, encoding: .utf8) {
        print(line)
        fflush(stdout)
    }
}

// ── 1. 判重常量与内存状态（仅 VisualQueue 串行访问） ──
let THUMB_W = 160
let THUMB_H = 90
let GRID_COLS = 8
let GRID_ROWS = 5
let TILE_W = THUMB_W / GRID_COLS
let TILE_H = THUMB_H / GRID_ROWS
let MENU_BAR_SKIP_Y = 2

var prevThumb: [UInt8]? = nil
var prevHist: [Float]? = nil
var prevDisplayID: CGDirectDisplayID = 0

let visualQueue = DispatchQueue(label: "com.davidlin.otus.agent.visual", qos: .utility)
let ocrQueue = DispatchQueue(label: "com.davidlin.otus.agent.ocr", qos: .utility)
let scriptQueue = DispatchQueue(label: "com.davidlin.otus.agent.script", qos: .userInitiated)

func makeThumbnail(_ cgImage: CGImage) -> [UInt8]? {
    let colorSpace = CGColorSpaceCreateDeviceGray()
    var raw = [UInt8](repeating: 0, count: THUMB_W * THUMB_H)
    guard let ctx = CGContext(
        data: &raw,
        width: THUMB_W,
        height: THUMB_H,
        bitsPerComponent: 8,
        bytesPerRow: THUMB_W,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else { return nil }
    ctx.interpolationQuality = .low
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: THUMB_W, height: THUMB_H))
    return raw
}

func histogram32(_ pixels: [UInt8]) -> [Float] {
    var bins = [Float](repeating: 0, count: 32)
    for b in pixels { bins[Int(b >> 3)] += 1.0 }
    let total = Float(pixels.count)
    if total > 0 { for i in 0..<32 { bins[i] /= total } }
    return bins
}

func bhattacharyyaDistance(_ h1: [Float], _ h2: [Float]) -> Float {
    var bc: Float = 0
    for i in 0..<32 { bc += sqrt(h1[i] * h2[i]) }
    return sqrt(max(0, 1.0 - bc))
}

func tiledPixelDiff(_ a: [UInt8], _ b: [UInt8], tolerance: Int) -> (global: Float, maxTile: Float) {
    guard a.count == b.count, a.count == THUMB_W * THUMB_H else { return (1.0, 1.0) }
    var globalChanged = 0
    var tileChanged = [Int](repeating: 0, count: GRID_COLS * GRID_ROWS)
    var tileTotal = [Int](repeating: 0, count: GRID_COLS * GRID_ROWS)

    for y in 0..<THUMB_H {
        let rowOffset = y * THUMB_W
        let tr = y / TILE_H
        let skipMenuBar = y < MENU_BAR_SKIP_Y
        for x in 0..<THUMB_W {
            let idx = rowOffset + x
            let isDiff = abs(Int(a[idx]) - Int(b[idx])) > tolerance
            if isDiff { globalChanged += 1 }
            if !skipMenuBar {
                let tc = x / TILE_W
                let tIdx = tr * GRID_COLS + tc
                tileTotal[tIdx] += 1
                if isDiff { tileChanged[tIdx] += 1 }
            }
        }
    }
    let globalRatio = Float(globalChanged) / Float(a.count)
    var maxTileRatio: Float = 0
    for i in 0..<tileChanged.count where tileTotal[i] > 0 {
        let r = Float(tileChanged[i]) / Float(tileTotal[i])
        if r > maxTileRatio { maxTileRatio = r }
    }
    return (globalRatio, maxTileRatio)
}

// ── 2. AX 上下文提取（AXTitle + AXDocument + windowBounds + CGDirectDisplayID） ──
struct WindowContext {
    var title: String?
    var documentPath: String?
    var axRect: CGRect?
    var displayID: CGDirectDisplayID = CGMainDisplayID()
    var backingScaleFactor: CGFloat = 2.0
    var bundleId: String = ""
}

func displayIDForScreen(_ screen: NSScreen) -> CGDirectDisplayID {
    return (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? CGMainDisplayID()
}

func axRectToCocoa(_ rect: CGRect) -> CGRect {
    guard let mainScreen = NSScreen.screens.first else { return rect }
    let flippedY = mainScreen.frame.maxY - (rect.origin.y + rect.height)
    return CGRect(x: rect.origin.x, y: flippedY, width: rect.width, height: rect.height)
}

func displayIDForCocoaPoint(_ p: NSPoint) -> CGDirectDisplayID {
    let screens = NSScreen.screens
    for s in screens where s.frame.contains(p) {
        return displayIDForScreen(s)
    }
    var best: (id: CGDirectDisplayID, dist: CGFloat) = (CGMainDisplayID(), .infinity)
    for s in screens {
        let d = hypot(p.x - s.frame.midX, p.y - s.frame.midY)
        if d < best.dist { best = (displayIDForScreen(s), d) }
    }
    return best.id
}

/// 将 AX 全局逻辑点矩形转换为目标显示器输出图片的真实像素坐标（先与显示器边界求交，防止左侧/顶部出界导致宽高偏大）。
func axRectToOutputPixels(axRect: CGRect, displayID: CGDirectDisplayID, outWidth: Int, outHeight: Int) -> [String: Any]? {
    let dispBounds = CGDisplayBounds(displayID)
    guard dispBounds.width > 0, dispBounds.height > 0, outWidth > 0, outHeight > 0 else { return nil }
    let visible = axRect.intersection(dispBounds)
    guard !visible.isNull, visible.width > 0, visible.height > 0 else { return nil }

    let scaleX = Double(outWidth) / Double(dispBounds.width)
    let scaleY = Double(outHeight) / Double(dispBounds.height)

    let relX = Double(visible.origin.x - dispBounds.origin.x)
    let relY = Double(visible.origin.y - dispBounds.origin.y)
    let px = max(0, min(outWidth - 1, Int((relX * scaleX).rounded())))
    let py = max(0, min(outHeight - 1, Int((relY * scaleY).rounded())))
    let pw = max(1, min(outWidth - px, Int((Double(visible.size.width) * scaleX).rounded())))
    let ph = max(1, min(outHeight - py, Int((Double(visible.size.height) * scaleY).rounded())))
    return ["x": px, "y": py, "w": pw, "h": ph, "displayId": Int(displayID)]
}

func readWindowContext(bundleId: String? = nil) -> WindowContext {
    var ctx = WindowContext()
    guard AXIsProcessTrusted() else { return ctx }

    var targetApp: NSRunningApplication? = nil
    if let b = bundleId, !b.isEmpty {
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == b {
            targetApp = front
        } else {
            targetApp = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == b }
        }
    } else {
        targetApp = NSWorkspace.shared.frontmostApplication
    }
    guard let app = targetApp else { return ctx }
    ctx.bundleId = app.bundleIdentifier ?? ""

    let appElem = AXUIElementCreateApplication(app.processIdentifier)
    // 超时保护：防止卡死 App 挂死 OtusAgent 主 RunLoop
    AXUIElementSetMessagingTimeout(appElem, 0.5)

    var winObj: AnyObject?
    if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &winObj) != .success {
        _ = AXUIElementCopyAttributeValue(appElem, kAXMainWindowAttribute as CFString, &winObj)
    }
    guard let w = winObj else { return ctx }
    let winElem = w as! AXUIElement
    AXUIElementSetMessagingTimeout(winElem, 0.5)

    var titleVal: AnyObject?
    if AXUIElementCopyAttributeValue(winElem, kAXTitleAttribute as CFString, &titleVal) == .success,
       let t = titleVal as? String, !t.isEmpty {
        ctx.title = t
    }

    var docVal: AnyObject?
    if AXUIElementCopyAttributeValue(winElem, kAXDocumentAttribute as CFString, &docVal) == .success,
       let d = docVal as? String, !d.isEmpty {
        ctx.documentPath = d
    }

    var posVal: AnyObject?
    var sizeVal: AnyObject?
    if AXUIElementCopyAttributeValue(winElem, kAXPositionAttribute as CFString, &posVal) == .success,
       AXUIElementCopyAttributeValue(winElem, kAXSizeAttribute as CFString, &sizeVal) == .success {
        var pos = CGPoint.zero
        var size = CGSize.zero
        if AXValueGetValue(posVal as! AXValue, .cgPoint, &pos),
           AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
           size.width > 0, size.height > 0 {
            let axRect = CGRect(origin: pos, size: size)
            let cocoaRect = axRectToCocoa(axRect)
            ctx.axRect = axRect
            ctx.displayID = displayIDForCocoaPoint(NSPoint(x: cocoaRect.midX, y: cocoaRect.midY))
        }
    }
    if let matchedScreen = NSScreen.screens.first(where: { displayIDForScreen($0) == ctx.displayID }) ?? NSScreen.main {
        ctx.backingScaleFactor = max(1.0, matchedScreen.backingScaleFactor)
    }
    return ctx
}

// ── 3. ScreenCaptureKit 单帧捕获 + 硬件 HEIC 编码 + 内存 OCR ──
func downscaleIfNeeded(_ cgImage: CGImage, maxWidth: Int) -> CGImage {
    guard maxWidth > 0, cgImage.width > maxWidth else { return cgImage }
    let scale = CGFloat(maxWidth) / CGFloat(cgImage.width)
    let newW = maxWidth
    let newH = max(1, Int((CGFloat(cgImage.height) * scale).rounded()))
    guard let cs = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
          ) else { return cgImage }
    ctx.interpolationQuality = .high
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
    return ctx.makeImage() ?? cgImage
}

func writeImage(_ cgImage: CGImage, to path: String, format: String, quality: Double) -> Int? {
    let dir = (path as NSString).deletingLastPathComponent
    let fm = FileManager.default
    try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let tmpPath = path + ".tmp"
    let utType = format == "heic" ? UTType.heic.identifier : UTType.jpeg.identifier
    let tmpUrl = URL(fileURLWithPath: tmpPath) as CFURL
    guard let dest = CGImageDestinationCreateWithURL(tmpUrl, utType as CFString, 1, nil) else { return nil }
    let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: max(0.2, min(0.95, quality))]
    CGImageDestinationAddImage(dest, cgImage, opts as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        try? fm.removeItem(atPath: tmpPath)
        return nil
    }
    do {
        if fm.fileExists(atPath: path) {
            try fm.removeItem(atPath: path)
        }
        try fm.moveItem(atPath: tmpPath, toPath: path)
    } catch {
        try? fm.removeItem(atPath: tmpPath)
        return nil
    }
    let attrs = try? fm.attributesOfItem(atPath: path)
    return (attrs?[.size] as? NSNumber)?.intValue
}

func runMemoryOcr(_ cgImage: CGImage, languages: [String]) -> (text: String, lines: [[String: Any]]) {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = languages
    request.usesLanguageCorrection = true
    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    do {
        try handler.perform([request])
    } catch {
        return ("", [])
    }
    var plain: [String] = []
    var lines: [[String: Any]] = []
    for obs in request.results ?? [] {
        if let cand = obs.topCandidates(1).first {
            let txt = cand.string
            plain.append(txt)
            let bb = obs.boundingBox
            let topY = max(0.0, min(1.0, 1.0 - Double(bb.origin.y) - Double(bb.size.height)))
            lines.append([
                "text": txt,
                "box": [
                    (Double(bb.origin.x) * 10000.0).rounded() / 10000.0,
                    (topY * 10000.0).rounded() / 10000.0,
                    (Double(bb.size.width) * 10000.0).rounded() / 10000.0,
                    (Double(bb.size.height) * 10000.0).rounded() / 10000.0
                ]
            ])
        }
    }
    return (plain.joined(separator: "\n"), lines)
}

@available(macOS 14.0, *)
func handleCaptureCommand(_ req: [String: Any]) {
    let reqId = (req["id"] as? String) ?? ""
    let outPath = (req["outPath"] as? String) ?? ""
    let format = ((req["format"] as? String) ?? "heic").lowercased()
    let maxWidth = (req["maxWidth"] as? Int) ?? 2560
    let quality = (req["quality"] as? Double) ?? 0.78
    let runOcr = (req["runOcr"] as? Bool) ?? false
    let force = (req["force"] as? Bool) ?? false
    let histThresh = Float((req["histThreshold"] as? Double) ?? 0.05)
    let pixThresh = Float((req["pixelThreshold"] as? Double) ?? 0.02)
    let tileThresh = Float((req["tiledThreshold"] as? Double) ?? 0.15)
    let tolerance = (req["pixelTolerance"] as? Int) ?? 30
    let langs = (req["languages"] as? [String]) ?? ["zh-Hans", "en-US"]
    let bundleId = req["bundleId"] as? String

    guard !outPath.isEmpty else {
        emitJSON(["v": 1, "id": reqId, "type": "capture_result", "status": "error", "error": "missing_out_path"])
        return
    }

    Task {
        let tStart = CFAbsoluteTimeGetCurrent()
        // 在主线程读取 AppKit / AX 状态，保证线程安全
        let winCtx = await MainActor.run { readWindowContext(bundleId: bundleId) }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard !content.displays.isEmpty else {
                emitJSON(["v": 1, "id": reqId, "type": "capture_result", "status": "error", "error": "no_display"])
                return
            }
            // 按 CGDirectDisplayID 精确匹配显示器，绝不依赖 NSScreen.screens 与 SCShareableContent 的下标顺序
            let display = content.displays.first { $0.displayID == winCtx.displayID } ?? content.displays[0]
            let displayID = display.displayID

            // 使用物理像素尺寸（Retina backingScaleFactor，避免被压成 1x 逻辑点发虚）
            let scale = max(1.0, winCtx.backingScaleFactor)
            let physW = Int((CGFloat(display.width) * scale).rounded())
            let physH = Int((CGFloat(display.height) * scale).rounded())
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let cfg = SCStreamConfiguration()
            cfg.width = physW > 0 ? physW : display.width
            cfg.height = physH > 0 ? physH : display.height
            cfg.showsCursor = true
            cfg.scalesToFit = false

            let rawCg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            let scMs = Int(((CFAbsoluteTimeGetCurrent() - tStart) * 1000).rounded())

            visualQueue.async {
                autoreleasepool {
                    guard let thumb = makeThumbnail(rawCg) else {
                        emitJSON(["v": 1, "id": reqId, "type": "capture_result", "status": "error", "error": "thumb_failed"])
                        return
                    }
                    let hist = histogram32(thumb)

                    var isDup = false
                    var diffPct: Float = 1.0
                    var globalDiff: Float = 1.0
                    var maxTileDiff: Float = 1.0

                    if !force, prevDisplayID == displayID, let pThumb = prevThumb, let pHist = prevHist {
                        let hDist = bhattacharyyaDistance(hist, pHist)
                        if hDist < histThresh {
                            let d = tiledPixelDiff(pThumb, thumb, tolerance: tolerance)
                            globalDiff = d.global
                            maxTileDiff = d.maxTile
                            diffPct = max(d.global, d.maxTile * 0.5)
                            if d.global < pixThresh && d.maxTile < tileThresh {
                                isDup = true
                            }
                        } else {
                            diffPct = hDist
                            globalDiff = hDist
                        }
                    }

                    if isDup {
                        emitJSON([
                            "v": 1, "id": reqId, "type": "capture_result", "status": "duplicate",
                            "globalDiff": Double(globalDiff), "maxTileDiff": Double(maxTileDiff)
                        ])
                        return
                    }

                    prevThumb = thumb
                    prevHist = hist
                    prevDisplayID = displayID

                    let tEncode = CFAbsoluteTimeGetCurrent()
                    let scaled = downscaleIfNeeded(rawCg, maxWidth: maxWidth)
                    guard let sizeBytes = writeImage(scaled, to: outPath, format: format, quality: quality) else {
                        emitJSON(["v": 1, "id": reqId, "type": "capture_result", "status": "error", "error": "encode_failed"])
                        return
                    }
                    let encodeMs = Int(((CFAbsoluteTimeGetCurrent() - tEncode) * 1000).rounded())

                    var result: [String: Any] = [
                        "v": 1,
                        "id": reqId,
                        "type": "capture_result",
                        "status": "saved",
                        "filePath": outPath,
                        "width": scaled.width,
                        "height": scaled.height,
                        "sizeBytes": sizeBytes,
                        "diffPct": Double(max(0, min(1, diffPct))),
                        "globalDiff": Double(globalDiff),
                        "maxTileDiff": Double(maxTileDiff),
                        "bundleId": winCtx.bundleId
                    ]
                    if let wt = winCtx.title { result["windowTitle"] = wt }
                    if let doc = winCtx.documentPath { result["documentPath"] = doc }
                    if let axRect = winCtx.axRect,
                       let pxBounds = axRectToOutputPixels(axRect: axRect, displayID: displayID, outWidth: scaled.width, outHeight: scaled.height) {
                        result["windowBounds"] = pxBounds
                    }

                    if runOcr {
                        ocrQueue.async {
                            autoreleasepool {
                                let tOcr = CFAbsoluteTimeGetCurrent()
                                let ocr = runMemoryOcr(scaled, languages: langs)
                                let ocrMs = Int(((CFAbsoluteTimeGetCurrent() - tOcr) * 1000).rounded())
                                let totalMs = Int(((CFAbsoluteTimeGetCurrent() - tStart) * 1000).rounded())
                                if totalMs >= 3000 {
                                    fputs("[OtusAgent] slow capture total=\(totalMs)ms sc=\(scMs)ms enc=\(encodeMs)ms ocr=\(ocrMs)ms\n", stderr)
                                }
                                result["ocrText"] = ocr.text
                                result["ocrLines"] = ocr.lines
                                emitJSON(result)
                            }
                        }
                    } else {
                        let totalMs = Int(((CFAbsoluteTimeGetCurrent() - tStart) * 1000).rounded())
                        if totalMs >= 3000 {
                            fputs("[OtusAgent] slow capture total=\(totalMs)ms sc=\(scMs)ms enc=\(encodeMs)ms\n", stderr)
                        }
                        emitJSON(result)
                    }
                }
            }
        } catch {
            emitJSON(["v": 1, "id": reqId, "type": "capture_result", "status": "error", "error": error.localizedDescription])
        }
    }
}

// ── 4. 命令行 stdin 接收线程 ──
DispatchQueue.global(qos: .userInteractive).async {
    while let line = readLine(strippingNewline: true) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { continue }
        guard let data = trimmed.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cmd = req["cmd"] as? String else {
            continue
        }
        let reqId = (req["id"] as? String) ?? ""

        switch cmd {
        case "ping":
            emitJSON([
                "v": 1, "id": reqId, "type": "pong", "ok": true,
                "screenAccess": CGPreflightScreenCaptureAccess(),
                "axTrusted": AXIsProcessTrusted(),
                "heicSupported": true
            ])
        case "capture":
            if #available(macOS 14.0, *) {
                handleCaptureCommand(req)
            } else {
                emitJSON(["v": 1, "id": reqId, "type": "capture_result", "status": "error", "error": "macos_14_required"])
            }
        case "window_context":
            let bId = req["bundleId"] as? String
            DispatchQueue.main.async {
                let ctx = readWindowContext(bundleId: bId)
                var resp: [String: Any] = ["v": 1, "id": reqId, "type": "window_context_result", "ok": true, "bundleId": ctx.bundleId, "displayId": Int(ctx.displayID)]
                if let t = ctx.title { resp["windowTitle"] = t }
                if let d = ctx.documentPath { resp["documentPath"] = d }
                if let axRect = ctx.axRect {
                    let dispBounds = CGDisplayBounds(ctx.displayID)
                    let scale = max(1.0, ctx.backingScaleFactor)
                    let physW = Int((dispBounds.width * scale).rounded())
                    let physH = Int((dispBounds.height * scale).rounded())
                    if let pxBounds = axRectToOutputPixels(axRect: axRect, displayID: ctx.displayID, outWidth: physW, outHeight: physH) {
                        resp["windowBounds"] = pxBounds
                    }
                }
                emitJSON(resp)
            }
        case "applescript":
            let b64 = (req["scriptBase64"] as? String) ?? ""
            scriptQueue.async {
                guard let sd = Data(base64Encoded: b64),
                      let src = String(data: sd, encoding: .utf8),
                      let script = NSAppleScript(source: src) else {
                    emitJSON(["v": 1, "id": reqId, "type": "applescript_result", "ok": false, "error": "bad_request"])
                    return
                }
                var info: NSDictionary?
                let out = script.executeAndReturnError(&info)
                if let info = info {
                    emitJSON([
                        "v": 1, "id": reqId, "type": "applescript_result", "ok": false,
                        "code": (info[NSAppleScript.errorNumber] as? Int) ?? 0,
                        "error": (info[NSAppleScript.errorMessage] as? String) ?? "AppleScript error"
                    ])
                } else {
                    emitJSON([
                        "v": 1, "id": reqId, "type": "applescript_result", "ok": true,
                        "out": out.stringValue ?? ""
                    ])
                }
            }
        case "reset_dedup":
            visualQueue.async {
                prevThumb = nil
                prevHist = nil
                prevDisplayID = 0
                emitJSON(["v": 1, "id": reqId, "type": "ack", "ok": true])
            }
        default:
            emitJSON(["v": 1, "id": reqId, "type": "error", "error": "unknown_cmd"])
        }
    }
    exit(0)
}

// ── 5. 全局事件与生命周期监听 ──
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

func frontmostBundleId() -> String { NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "" }
func frontmostName() -> String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "" }

NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
    let loc = NSEvent.mouseLocation
    let ts = Int(Date().timeIntervalSince1970 * 1000)
    emitJSON([
        "v": 1, "type": "event", "event": "click",
        "button": event.type == .leftMouseDown ? "left" : "right",
        "x": Int(loc.x), "y": Int(loc.y), "timestamp": ts,
        "bundleId": frontmostBundleId(), "appName": frontmostName()
    ])
}

NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { event in
    let ts = Int(Date().timeIntervalSince1970 * 1000)
    emitJSON([
        "v": 1, "type": "event", "event": "keypress",
        "keyCode": Int(event.keyCode), "modifiers": Int(event.modifierFlags.rawValue),
        "timestamp": ts, "bundleId": frontmostBundleId(), "appName": frontmostName()
    ])
}

let nc = NSWorkspace.shared.notificationCenter
nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { note in
    let ts = Int(Date().timeIntervalSince1970 * 1000)
    guard let nsApp = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
    let bundle = nsApp.bundleIdentifier ?? ""
    var payload: [String: Any] = [
        "v": 1, "type": "event", "event": "app_focus",
        "timestamp": ts, "bundleId": bundle, "appName": nsApp.localizedName ?? ""
    ]
    let ctx = readWindowContext(bundleId: bundle)
    if let t = ctx.title { payload["windowTitle"] = t }
    if let d = ctx.documentPath { payload["documentPath"] = d }
    payload["displayId"] = Int(ctx.displayID)
    emitJSON(payload)
}

let dnc = DistributedNotificationCenter.default()
dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: nil) { _ in
    emitJSON(["v": 1, "type": "event", "event": "lock", "timestamp": Int(Date().timeIntervalSince1970 * 1000)])
}
dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: nil) { _ in
    emitJSON(["v": 1, "type": "event", "event": "unlock", "timestamp": Int(Date().timeIntervalSince1970 * 1000)])
}
nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in
    emitJSON(["v": 1, "type": "event", "event": "sleep", "timestamp": Int(Date().timeIntervalSince1970 * 1000)])
}
nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
    emitJSON(["v": 1, "type": "event", "event": "wake", "timestamp": Int(Date().timeIntervalSince1970 * 1000)])
}
nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: nil) { _ in
    emitJSON(["v": 1, "type": "event", "event": "screens_sleep", "timestamp": Int(Date().timeIntervalSince1970 * 1000)])
}
nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: nil) { _ in
    emitJSON(["v": 1, "type": "event", "event": "screens_wake", "timestamp": Int(Date().timeIntervalSince1970 * 1000)])
}
NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil) { _ in
    visualQueue.async {
        prevThumb = nil
        prevHist = nil
        prevDisplayID = 0
    }
    emitJSON(["v": 1, "type": "event", "event": "displays_changed", "timestamp": Int(Date().timeIntervalSince1970 * 1000)])
}

emitJSON([
    "v": 1, "type": "ready",
    "screenAccess": CGPreflightScreenCaptureAccess(),
    "axTrusted": AXIsProcessTrusted(),
    "heicSupported": true
])

app.run()
