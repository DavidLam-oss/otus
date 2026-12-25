import Cocoa
import CoreGraphics

// 缩略图尺寸：160x90（划分 8×5 = 40 个网格块，每块 20×18 = 360 像素）
let THUMB_W = 160
let THUMB_H = 90
let GRID_COLS = 8
let GRID_ROWS = 5
let TILE_W = THUMB_W / GRID_COLS
let TILE_H = THUMB_H / GRID_ROWS
// 顶部菜单栏极窄条（约 2.2%，对应 1600px 屏上 ~35px，仅跳过时钟/网速微变区）
let MENU_BAR_SKIP_Y = 2

func getThumbnail(path: String) -> [UInt8]? {
    guard let img = NSImage(contentsOfFile: path) else { return nil }
    guard let cgImage = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }

    let colorSpace = CGColorSpaceCreateDeviceGray()
    var rawData = [UInt8](repeating: 0, count: THUMB_W * THUMB_H)

    guard let ctx = CGContext(
        data: &rawData,
        width: THUMB_W,
        height: THUMB_H,
        bitsPerComponent: 8,
        bytesPerRow: THUMB_W,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else { return nil }

    ctx.interpolationQuality = .low
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: THUMB_W, height: THUMB_H))
    return rawData
}

func histogram32(_ pixels: [UInt8]) -> [Float] {
    var bins = [Float](repeating: 0, count: 32)
    for b in pixels {
        bins[Int(b >> 3)] += 1.0
    }
    let total = Float(pixels.count)
    if total > 0 {
        for i in 0..<32 { bins[i] /= total }
    }
    return bins
}

func bhattacharyyaDistance(_ h1: [Float], _ h2: [Float]) -> Float {
    var bc: Float = 0
    for i in 0..<32 {
        bc += sqrt(h1[i] * h2[i])
    }
    return sqrt(max(0, 1.0 - bc))
}

/// 同时计算全局像素变化率 + 8×5 局部网格最大变化率。
/// 防止大屏上 3 行红色报错 / 小弹窗 / Toast（全局仅 0.3%–1.5%）被全局 2% 阈值静默吞掉。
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
    for i in 0..<tileChanged.count {
        if tileTotal[i] > 0 {
            let r = Float(tileChanged[i]) / Float(tileTotal[i])
            if r > maxTileRatio { maxTileRatio = r }
        }
    }
    return (globalRatio, maxTileRatio)
}

let args = CommandLine.arguments
if args.count < 3 {
    exit(1)
}

let img1 = args[1]
let img2 = args[2]
let histThreshold: Float = args.count >= 4 ? (Float(args[3]) ?? 0.05) : 0.05
let pixelThreshold: Float = args.count >= 5 ? (Float(args[4]) ?? 0.02) : 0.02
let pixelTolerance: Int = args.count >= 6 ? (Int(args[5]) ?? 30) : 30
let tileThreshold: Float = args.count >= 7 ? (Float(args[6]) ?? 0.15) : 0.15

guard let t1 = getThumbnail(path: img1),
      let t2 = getThumbnail(path: img2) else {
    exit(1)
}

// 第一级：32-bin 直方图
let h1 = histogram32(t1)
let h2 = histogram32(t2)
let histDist = bhattacharyyaDistance(h1, h2)

if histDist >= histThreshold {
    print("changed:\(histDist)")
    exit(1)
}

// 第二级：全局 + 8×5 局部网格最大差分
let diff = tiledPixelDiff(t1, t2, tolerance: pixelTolerance)
if diff.global >= pixelThreshold || diff.maxTile >= tileThreshold {
    let score = max(diff.global, diff.maxTile * 0.5)
    print("changed:\(score):global=\(diff.global):maxTile=\(diff.maxTile)")
    exit(1)
} else {
    print("duplicate:\(diff.global):maxTile=\(diff.maxTile)")
    exit(0)
}
