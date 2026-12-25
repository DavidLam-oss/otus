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

// ── 2. AX 上下文提取（AXTitle + AXDocument + windowBounds） ──
struct WindowContext {
    var title: String?
    var documentPath: String?
    var bounds: [String: Any]?
    var displayIndex: Int = 1
    var bundleId: String = ""
}

func axRectToCocoa(_ rect: CGRect) -> CGRect {
    guard let mainScreen = NSScreen.screens.first else { return rect }
    let flippedY = mainScreen.frame.maxY - (rect.origin.y + rect.height)
    return CGRect(x: rect.origin.x, y: flippedY, width: rect.width, height: rect.height)
}

func displayIndexForCocoaPoint(_ p: NSPoint) -> Int {
    let screens = NSScreen.screens
    for (i, s) in screens.enumerated() where s.frame.contains(p) {
        return i + 1
    }
    var best = (idx: 1, dist: CGFloat.infinity)
    for (i, s) in screens.enumerated() {
        let d = hypot(p.x - s.frame.midX, p.y - s.frame.midY)
        if d < best.dist { best = (i + 1, d) }
    }
    return best.idx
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
    var winObj: AnyObject?
    if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &winObj) != .success {
        _ = AXUIElementCopyAttributeValue(appElem, kAXMainWindowAttribute as CFString, &winObj)
    }
    guard let w = winObj else { return ctx }
    let winElem = w as! AXUIElement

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
            let cocoaRect = axRectToCocoa(CGRect(origin: pos, size: size))
            let dispIdx = displayIndexForCocoaPoint(NSPoint(x: cocoaRect.midX, y: cocoaRect.midY))
            ctx.displayIndex = dispIdx
            let screen = NSScreen.screens[max(0, min(NSScreen.screens.count - 1, dispIdx - 1))]
            // 转为相对目标屏幕左上角原点坐标，供导出裁窗使用
            let relX = max(0, pos.x - (screen.frame.origin.x))
            let relY = max(0, pos.y)
            ctx.bounds = [
                "x": Int(relX.rounded()),
                "y": Int(relY.rounded()),
                "w": Int(size.width.rounded()),
                "h": Int(size.height.rounded()),
                "display": dispIdx
            ]
        }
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
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let utType = format == "heic" ? UTType.heic.identifier : UTType.jpeg.identifier
    let url = URL(fileURLWithPath: path) as CFURL
    guard let dest = CGImageDestinationCreateWithURL(url, utType as CFString, 1, nil) else { return nil }
    let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: max(0.2, min(0.95, quality))]
    CGImageDestinationAddImage(dest, cgImage, opts as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    let attrs = try? FileManager.default.attributesOfItem(atPath: path)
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
        let winCtx = readWindowContext(bundleId: bundleId)
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard !content.displays.isEmpty else {
                emitJSON(["v": 1, "id": reqId, "type": "capture_result", "status": "error", "error": "no_display"])
                return
            }
            let targetIdx = max(0, min(content.displays.count - 1, winCtx.displayIndex - 1))
            let display = content.displays[targetIdx]
            let displayID = display.displayID

            let filter = SCContentFilter(display: display, excludingWindows: [])
            let cfg = SCStreamConfiguration()
            cfg.width = display.width
            cfg.height = display.height
            cfg.showsCursor = true
            cfg.scalesToFit = false

            let rawCg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)

            visualQueue.async {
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

                let scaled = downscaleIfNeeded(rawCg, maxWidth: maxWidth)
                guard let sizeBytes = writeImage(scaled, to: outPath, format: format, quality: quality) else {
                    emitJSON(["v": 1, "id": reqId, "type": "capture_result", "status": "error", "error": "encode_failed"])
                    return
                }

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
                if let b = winCtx.bounds { result["windowBounds"] = b }

                if runOcr {
                    ocrQueue.async {
                        let ocr = runMemoryOcr(scaled, languages: langs)
                        result["ocrText"] = ocr.text
                        result["ocrLines"] = ocr.lines
                        emitJSON(result)
                    }
                } else {
                    emitJSON(result)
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
            let ctx = readWindowContext(bundleId: bId)
            var resp: [String: Any] = ["v": 1, "id": reqId, "type": "window_context_result", "ok": true, "bundleId": ctx.bundleId]
            if let t = ctx.title { resp["windowTitle"] = t }
            if let d = ctx.documentPath { resp["documentPath"] = d }
            if let b = ctx.bounds { resp["windowBounds"] = b }
            emitJSON(resp)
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
    if let b = ctx.bounds { payload["windowBounds"] = b }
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

emitJSON([
    "v": 1, "type": "ready",
    "screenAccess": CGPreflightScreenCaptureAccess(),
    "axTrusted": AXIsProcessTrusted(),
    "heicSupported": true
])

app.run()
