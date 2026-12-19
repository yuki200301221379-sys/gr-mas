import ReplayKit
import Network

/// 画面収録の拡張。0.4秒ごとに画面を解析し、読めたら本体アプリへ送る。
/// 個体値が確定したら、そのフレームでOCR（CP・HP・吹き出しの文字）も行う。
/// 吹き出しの文字は少しずつ表示されることがあるので、1.5秒後にもう一度OCRする
final class SampleHandler: RPBroadcastSampleHandler {

    private let analyzer = AppraisalBarAnalyzer()
    private let sendQueue = DispatchQueue(label: "pogoiv.broadcast.send")
    private var connection: NWConnection?

    private let interval: CFAbsoluteTime = 0.4
    private var lastAnalyzed: CFAbsoluteTime = 0

    private var candidate: AppraisalIV?
    private var candidateCount = 0
    private var missCount = 0

    private var sentIV: AppraisalIV?
    private var sentMessage = ""
    private var reOCRAt: CFAbsoluteTime?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let conn = NWConnection(host: "127.0.0.1", port: 50505, using: .udp)
        conn.start(queue: sendQueue)
        connection = conn
        send("START")
    }

    override func broadcastFinished() {
        send("STOP")
        sendQueue.asyncAfter(deadline: .now() + 0.2) { [connection] in
            connection?.cancel()
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer,
                                      with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }

        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastAnalyzed >= interval else { return }
        lastAnalyzed = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        autoreleasepool {
            guard let iv = try? analyzer.analyze(pixelBuffer: pixelBuffer) else {
                candidate = nil
                candidateCount = 0
                missCount += 1
                if missCount >= 3 {      // 鑑定画面を閉じた → 次に開いたら送り直す
                    sentIV = nil
                    reOCRAt = nil
                }
                return
            }
            missCount = 0

            if iv == candidate {
                candidateCount += 1
            } else {
                candidate = iv
                candidateCount = 1
            }
            guard candidateCount >= 2 else { return }

            if iv != sentIV {
                sentIV = iv
                reOCRAt = now + 1.5
                sendReading(iv, pixelBuffer)
            } else if let t = reOCRAt, now >= t {
                reOCRAt = nil
                sendReading(iv, pixelBuffer)
            }
        }
    }

    private func sendReading(_ iv: AppraisalIV, _ pixelBuffer: CVPixelBuffer) {
        let text: ScreenText? = ScreenTextReader.read(pixelBuffer: pixelBuffer)

        var cpString = ""
        if let cp = text?.cp { cpString = String(cp) }
        var hpString = ""
        if let hp = text?.hp { hpString = String(hp) }
        let bubble: String = (text?.bubble ?? "").replacingOccurrences(of: "\t", with: "")

        var fields: [String] = ["IV"]
        fields.append(String(iv.attack))
        fields.append(String(iv.defense))
        fields.append(String(iv.stamina))
        fields.append(cpString)
        fields.append(hpString)
        fields.append(bubble)
        let message: String = fields.joined(separator: "\t")
        guard message != sentMessage else { return }
        sentMessage = message
        send(message)
    }

    private func send(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }
}
