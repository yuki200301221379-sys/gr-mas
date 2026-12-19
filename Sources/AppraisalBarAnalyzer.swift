import CoreGraphics
import CoreImage
import CoreVideo

/// 個体値（0〜15 ×3）
struct AppraisalIV: Equatable {
    var attack: Int
    var defense: Int
    var stamina: Int

    var total: Int { attack + defense + stamina }
    var percent: Double { Double(total) / 45.0 * 100.0 }
}

/// ポケモンGOの個体値鑑定画面から、攻撃・防御・HPの3本のバーを探して数値化する。
///
/// 方針：
/// 1. 画像を縮小し、各ピクセルを「塗り（オレンジ〜赤）」「空き（薄いグレー）」「その他」に分類
/// 2. 画面下部で「塗り＋空き」が横に長く続く行を探し、まとまりをバー候補にする
/// 3. 左右の位置がそろった3本を選び、バーの長さに対する塗りの割合 × 15 を個体値とする
///
/// ※ 色のしきい値は推定値です。実際のスクショで `lastDebug` を見ながら Config を調整してください。
final class AppraisalBarAnalyzer {

    struct Config {
        /// 解析用に縮小する横幅（px）。小さいほど速く省メモリ
        var processingWidth = 540
        /// 画面の上から何割より下を探すか（鑑定パネルは画面下部）
        var searchStartFraction = 0.45
        /// バーとみなす最小の横幅（画面幅に対する割合）
        var minBarWidthFraction = 0.20
        /// バー内の区切り線（白い隙間）として許容する幅（画面幅に対する割合）
        var maxGapFraction = 0.015
        /// 1本のバーの最小の高さ（縮小後の行数）
        var minBandRows = 3
        /// 1本のバーの最大の高さ（画面の高さに対する割合）。これより太い塊は除外
        var maxBandRowsFraction = 0.03
        /// 3本の左右位置のズレの許容量（画面幅に対する割合）
        var alignTolerance = 0.04

        // 塗り部分：オレンジ〜赤（15のときは赤系になる）
        var fillHueMax = 50.0        // 0°〜この値、または fillHueWrapMin〜360° を塗りとみなす
        var fillHueWrapMin = 335.0
        var fillMinSaturation = 0.35
        var fillMinValue = 0.55

        // 空き部分：彩度の低い薄いグレー（背景の白より少し暗い）
        var trackMaxSaturation = 0.10
        var trackMinValue = 0.70
        var trackMaxValue = 0.95
    }

    struct Band {
        var top: Int
        var bottom: Int
        var start: Int
        var end: Int
        var width: Int { end - start + 1 }
    }

    struct DebugInfo {
        var imageWidth: Int
        var imageHeight: Int
        var allBands: [Band]
        var chosenBands: [Band]
        var ratios: [Double]
    }

    enum AnalyzeError: Error, CustomStringConvertible {
        case imageConversionFailed
        case barsNotFound(foundBands: Int)

        var description: String {
            switch self {
            case .imageConversionFailed: return "画像の変換に失敗しました"
            case .barsNotFound(let n): return "鑑定バーが見つかりません（候補 \(n) 本）"
            }
        }
    }

    var config = Config()
    private(set) var lastDebug: DebugInfo?
    private let ciContext = CIContext()

    init(config: Config = Config()) {
        self.config = config
    }

    // MARK: - 入口

    /// 画面収録（ReplayKit）のフレームから解析
    func analyze(pixelBuffer: CVPixelBuffer) throws -> AppraisalIV {
        let ci = CIImage(cvPixelBuffer: pixelBuffer)
        let scale = Double(config.processingWidth) / ci.extent.width
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ciContext.createCGImage(scaled, from: scaled.extent) else {
            throw AnalyzeError.imageConversionFailed
        }
        return try analyze(cg)
    }

    /// スクリーンショットなどのCGImageから解析
    func analyze(_ image: CGImage) throws -> AppraisalIV {
        let (pixels, w, h) = try rgba(from: image, targetWidth: config.processingWidth)
        let classes = classify(pixels: pixels, width: w, height: h)
        let bands = findBands(classes: classes, width: w, height: h)

        guard let chosen = chooseThreeBars(bands, width: w) else {
            lastDebug = DebugInfo(imageWidth: w, imageHeight: h,
                                  allBands: bands, chosenBands: [], ratios: [])
            throw AnalyzeError.barsNotFound(foundBands: bands.count)
        }

        let ratios = chosen.map { fillRatio(of: $0, classes: classes, width: w) }
        lastDebug = DebugInfo(imageWidth: w, imageHeight: h,
                              allBands: bands, chosenBands: chosen, ratios: ratios)

        let ivs = ratios.map { min(15, max(0, Int(($0 * 15).rounded()))) }
        return AppraisalIV(attack: ivs[0], defense: ivs[1], stamina: ivs[2])
    }

    // MARK: - ピクセル取得

    private func rgba(from image: CGImage, targetWidth: Int) throws -> ([UInt8], Int, Int) {
        let w = min(targetWidth, image.width)
        let h = max(1, Int(Double(image.height) * Double(w) / Double(image.width)))
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = data.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw AnalyzeError.imageConversionFailed }
        return (data, w, h) // data の先頭行 = 画像の上端
    }

    // MARK: - 分類

    private enum PixelClass: UInt8 { case other = 0, fill = 1, track = 2 }

    private func classify(pixels: [UInt8], width w: Int, height h: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h)
        let startY = Int(Double(h) * config.searchStartFraction)
        for y in startY..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let (hue, s, v) = Self.hsv(pixels[i], pixels[i + 1], pixels[i + 2])
                let isFillHue = hue <= config.fillHueMax || hue >= config.fillHueWrapMin
                if isFillHue && s >= config.fillMinSaturation && v >= config.fillMinValue {
                    out[y * w + x] = PixelClass.fill.rawValue
                } else if s <= config.trackMaxSaturation
                            && v >= config.trackMinValue && v <= config.trackMaxValue {
                    out[y * w + x] = PixelClass.track.rawValue
                }
            }
        }
        return out
    }

    // MARK: - バー候補の検出

    private func findBands(classes: [UInt8], width w: Int, height h: Int) -> [Band] {
        let startY = Int(Double(h) * config.searchStartFraction)
        let minWidth = Int(Double(w) * config.minBarWidthFraction)
        let maxGap = max(1, Int(Double(w) * config.maxGapFraction))
        let edgeTol = max(2, Int(Double(w) * 0.03))
        let maxRows = max(config.minBandRows, Int(Double(h) * config.maxBandRowsFraction))

        var bands: [Band] = []
        var current: Band?

        func closeCurrent() {
            if let b = current {
                let rows = b.bottom - b.top + 1
                if rows >= config.minBandRows && rows <= maxRows { bands.append(b) }
            }
            current = nil
        }

        for y in startY..<h {
            guard let run = longestRun(classes: classes, y: y, width: w, maxGap: maxGap),
                  run.end - run.start + 1 >= minWidth else {
                closeCurrent()
                continue
            }
            if var b = current,
               abs(b.start - run.start) <= edgeTol,
               abs(b.end - run.end) <= edgeTol {
                b.bottom = y
                b.start = min(b.start, run.start)
                b.end = max(b.end, run.end)
                current = b
            } else {
                closeCurrent()
                current = Band(top: y, bottom: y, start: run.start, end: run.end)
            }
        }
        closeCurrent()
        return bands
    }

    /// 1行の中で「塗り or 空き」が（小さな隙間を挟みつつ）最も長く続く区間
    private func longestRun(classes: [UInt8], y: Int, width w: Int,
                            maxGap: Int) -> (start: Int, end: Int)? {
        var bestStart = -1, bestEnd = -2
        var curStart = -1, lastHit = -1
        let base = y * w
        for x in 0..<w where classes[base + x] != 0 {
            if curStart < 0 || x - lastHit - 1 > maxGap {
                curStart = x
            }
            lastHit = x
            if lastHit - curStart > bestEnd - bestStart {
                bestStart = curStart
                bestEnd = lastHit
            }
        }
        return bestStart >= 0 ? (bestStart, bestEnd) : nil
    }

    /// 左右の位置と間隔がそろった連続3本を選ぶ（上から攻撃・防御・HP）
    private func chooseThreeBars(_ bands: [Band], width w: Int) -> [Band]? {
        guard bands.count >= 3 else { return nil }
        let tol = Double(w) * config.alignTolerance
        var best: (score: Double, bars: [Band])?

        for i in 0...(bands.count - 3) {
            let trio = Array(bands[i..<(i + 3)])
            let starts = trio.map { Double($0.start) }
            let ends = trio.map { Double($0.end) }
            let startSpread = starts.max()! - starts.min()!
            let endSpread = ends.max()! - ends.min()!
            guard startSpread <= tol, endSpread <= tol else { continue }

            let gap1 = Double(trio[1].top - trio[0].top)
            let gap2 = Double(trio[2].top - trio[1].top)
            let score = startSpread + endSpread + abs(gap1 - gap2)
            if best == nil || score < best!.score {
                best = (score, trio)
            }
        }
        return best?.bars
    }

    // MARK: - 塗りの割合

    private func fillRatio(of band: Band, classes: [UInt8], width w: Int) -> Double {
        // 上下の丸みを避けて中央付近の行だけを見る
        let rows = band.bottom - band.top + 1
        let from = band.top + rows / 4
        let to = max(from, band.bottom - rows / 4)

        var ratios: [Double] = []
        for y in from...to {
            var rightmostFill = -1
            for x in band.start...band.end where classes[y * w + x] == PixelClass.fill.rawValue {
                rightmostFill = x
            }
            let filled = rightmostFill >= band.start ? rightmostFill - band.start + 1 : 0
            ratios.append(Double(filled) / Double(band.width))
        }
        ratios.sort()
        return ratios[ratios.count / 2] // 中央値
    }

    // MARK: - 色変換

    /// RGB(0-255) → (色相 0-360, 彩度 0-1, 明度 0-1)
    @inline(__always)
    static func hsv(_ r8: UInt8, _ g8: UInt8, _ b8: UInt8) -> (Double, Double, Double) {
        let r = Double(r8) / 255, g = Double(g8) / 255, b = Double(b8) / 255
        let mx = max(r, g, b), mn = min(r, g, b)
        let d = mx - mn
        let s = mx == 0 ? 0 : d / mx
        var h = 0.0
        if d > 0 {
            if mx == r { h = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = 60 * ((b - r) / d + 2) }
            else { h = 60 * ((r - g) / d + 4) }
        }
        if h < 0 { h += 360 }
        return (h, s, mx)
    }
}
