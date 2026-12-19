import Vision
import CoreVideo
import CoreGraphics

/// 画面の文字（CP・HP・鑑定時の吹き出し）をVisionのOCRで読み取る。
/// 画面収録の拡張と本体アプリ（スクショ確認用）の両方で使う
struct ScreenText {
    var cp: Int?
    var hp: Int?
    /// 画面下の吹き出しの文字（「このドドゲザンは〜」）。ニックネームを付けていても種類が分かる
    var bubble: String
}

enum ScreenTextReader {

    static func read(pixelBuffer: CVPixelBuffer) -> ScreenText? {
        perform(VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:]))
    }

    static func read(cgImage: CGImage) -> ScreenText? {
        perform(VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:]))
    }

    private struct Line {
        let text: String
        let top: CGFloat      // 画面の上端からの位置（0〜1）
        let x: CGFloat
        let height: CGFloat
    }

    private static func perform(_ handler: VNImageRequestHandler) -> ScreenText? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ja-JP", "en-US"]
        request.usesLanguageCorrection = false   // ポケモン名が辞書の単語に直されないように
        request.minimumTextHeight = 0.01

        do { try handler.perform([request]) } catch { return nil }
        guard let observations = request.results else { return nil }

        let lines = observations.compactMap { o -> Line? in
            guard let text = o.topCandidates(1).first?.string else { return nil }
            let box = o.boundingBox  // 左下原点
            return Line(text: text, top: 1 - box.maxY, x: box.minX, height: box.height)
        }
        .sorted { abs($0.top - $1.top) < 0.01 ? $0.x < $1.x : $0.top < $1.top }

        return ScreenText(cp: findCP(lines), hp: findHP(lines), bubble: findBubble(lines))
    }

    /// 画面上部の大きな数字（時計の「22:05」や電池残量は除く）
    private static func findCP(_ lines: [Line]) -> Int? {
        let candidates = lines.filter { $0.top < 0.13 && !$0.text.contains(":") }
        var best: (value: Int, score: CGFloat)?
        for line in candidates {
            guard let n = numbers(in: line.text).filter({ (10...9999).contains($0) }).max() else { continue }
            var score = line.height
            if line.text.uppercased().contains("CP") { score += 1 }
            if best == nil || score > best!.score { best = (n, score) }
        }
        return best?.value
    }

    /// 「125 / 125 HP」の最大HP
    private static func findHP(_ lines: [Line]) -> Int? {
        let middle = lines.filter { $0.top > 0.3 && $0.top < 0.65 }
        let texts = middle.map(\.text) + [middle.map(\.text).joined(separator: " ")]
        for text in texts where text.uppercased().contains("HP") {
            let nums = numbers(in: text)
            if nums.count >= 2 { return nums[1] }
        }
        return nil
    }

    private static func findBubble(_ lines: [Line]) -> String {
        lines.filter { $0.top > 0.78 }
            .map(\.text)
            .joined()
            .replacingOccurrences(of: " ", with: "")
    }

    private static func numbers(in text: String) -> [Int] {
        var result: [Int] = []
        var current = ""
        for ch in text {
            if ch.isASCII && ch.isNumber {
                current.append(ch)
            } else if !current.isEmpty {
                if let n = Int(current) { result.append(n) }
                current = ""
            }
        }
        if let n = Int(current) { result.append(n) }
        return result
    }
}
