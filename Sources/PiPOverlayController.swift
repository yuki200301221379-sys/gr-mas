import AVKit
import UIKit

/// 任意のテキストをPiP（ピクチャ・イン・ピクチャ）の小窓に表示するコントローラ。
/// - iOS 15以降・実機専用（シミュレータではPiPが不安定）
/// - Xcodeの Signing & Capabilities → Background Modes で
///   「Audio, AirPlay, and Picture in Picture」をオンにすること
/// - メインスレッドから呼び出すこと
final class PiPOverlayController: NSObject, ObservableObject {

    @Published private(set) var isPossible = false   // PiPを開始できる状態か
    @Published private(set) var isActive = false     // PiP表示中か

    /// 画面上のどこかに（小さくてもよいので）表示しておく必要があるレイヤー
    let displayLayer = AVSampleBufferDisplayLayer()

    private var pipController: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?

    /// 小窓の解像度。縦横比がそのまま小窓の形になる
    private let renderSize = CGSize(width: 600, height: 340)

    private var lastTitle = "個体値"
    private var lastLines: [String] = ["待機中…"]

    override init() {
        super.init()
        configureAudioSession()
        displayLayer.videoGravity = .resizeAspect
        setupPiP()
        show(title: lastTitle, lines: lastLines)
    }

    // MARK: - 公開API

    func start() {
        pipController?.startPictureInPicture()
    }

    func stop() {
        pipController?.stopPictureInPicture()
    }

    /// 小窓の表示内容を更新する（PiP表示中でも即座に反映される）
    func show(title: String, lines: [String]) {
        lastTitle = title
        lastLines = lines
        guard let pixelBuffer = renderPixelBuffer(title: title, lines: lines),
              let sample = makeSampleBuffer(from: pixelBuffer) else { return }
        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        displayLayer.enqueue(sample)
    }

    // MARK: - セットアップ

    private func configureAudioSession() {
        // ポケGOの音を止めないよう mixWithOthers を指定
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    private func setupPiP() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            print("この端末はPiP非対応です")
            return
        }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.requiresLinearPlayback = true                       // 早送りボタン等を隠す
        controller.canStartPictureInPictureAutomaticallyFromInline = true // ホームに戻ると自動でPiP化

        possibleObservation = controller.observe(
            \.isPictureInPicturePossible, options: [.initial, .new]
        ) { [weak self] c, _ in
            DispatchQueue.main.async { self?.isPossible = c.isPictureInPicturePossible }
        }
        pipController = controller
    }

    // MARK: - 描画

    private func renderPixelBuffer(title: String, lines: [String]) -> CVPixelBuffer? {
        let width = Int(renderSize.width)
        let height = Int(renderSize.height)
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_32BGRA,
                                  attrs as CFDictionary, &buffer) == kCVReturnSuccess,
              let pixelBuffer = buffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        // UIKitの座標系（左上原点）に合わせる
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        // 背景
        UIColor(white: 0.08, alpha: 1).setFill()
        context.fill(CGRect(origin: .zero, size: renderSize))

        // 横幅に収まらない行は文字を小さくする
        let maxWidth = renderSize.width - 40
        func draw(_ text: String, size: CGFloat, weight: UIFont.Weight, color: UIColor, y: CGFloat) {
            var fontSize = size
            var attributed = NSMutableAttributedString(string: text)
            repeat {
                attributed = Self.styled(text, font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: weight),
                                         color: color)
                fontSize -= 2
            } while attributed.size().width > maxWidth && fontSize > 16
            attributed.draw(at: CGPoint(x: 20, y: y))
        }

        draw(title, size: 38, weight: .bold, color: .systemOrange, y: 12)
        var y: CGFloat = 70
        for line in lines.prefix(4) {
            draw(line, size: 36, weight: .semibold, color: .white, y: y)
            y += 66
        }
        return pixelBuffer
    }

    /// 順位に応じて行全体の色を変える：1ケタ（9位まで）は金色、2ケタ（99位まで）はピンク
    static let goldColor = UIColor(red: 1.0, green: 0.82, blue: 0.2, alpha: 1)
    static let pinkColor = UIColor(red: 1.0, green: 0.45, blue: 0.75, alpha: 1)

    static func styled(_ text: String, font: UIFont, color: UIColor) -> NSMutableAttributedString {
        var lineColor = color
        if let regex = try? NSRegularExpression(pattern: "([0-9]+)位") {
            let ns = text as NSString
            if let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
               let rank = Int(ns.substring(with: match.range(at: 1))) {
                if rank < 10 {
                    lineColor = goldColor
                } else if rank < 100 {
                    lineColor = pinkColor
                }
            }
        }
        return NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: lineColor])
    }

    private func makeSampleBuffer(from pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &format
        ) == noErr, let format else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }

        // タイムスタンプを無視して即表示させる
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }
}

// MARK: - 再生デリゲート（ライブ映像として振る舞わせる）

extension PiPOverlayController: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    setPlaying playing: Bool) {}

    func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        // 無限長 = ライブ扱い（シークバーが出ない）
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController) -> Bool { false }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

// MARK: - PiPの状態通知

extension PiPOverlayController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        isActive = true
        show(title: lastTitle, lines: lastLines) // 開始直後に黒画面になるのを防ぐ
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        isActive = false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        print("PiP開始失敗: \(error)")
    }
}

// MARK: - SwiftUIでdisplayLayerを画面に置くためのビュー

import SwiftUI

struct PiPLayerHost: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.attach(displayLayer)
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {}

    final class HostView: UIView {
        private weak var hosted: AVSampleBufferDisplayLayer?

        func attach(_ layer: AVSampleBufferDisplayLayer) {
            hosted = layer
            self.layer.addSublayer(layer)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            hosted?.frame = bounds
        }
    }
}
