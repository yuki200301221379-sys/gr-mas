import ReplayKit
import Network

/// 画面収録の拡張（Broadcast Upload Extension）。
/// 収録中の画面を0.4秒ごとに解析し、鑑定バーが読めたら本体アプリへ送る。
/// 本体とはApp Groupを使わず、端末内の通信（127.0.0.1のUDP）でやり取りする。
/// ※ 拡張はメモリ上限が約50MBなので、重い処理は入れないこと
final class SampleHandler: RPBroadcastSampleHandler {

    private let analyzer = AppraisalBarAnalyzer()
    private let sendQueue = DispatchQueue(label: "pogoiv.broadcast.send")
    private var connection: NWConnection?

    private let interval: CFAbsoluteTime = 0.4
    private var lastAnalyzed: CFAbsoluteTime = 0

    // 鑑定バーは開いた直後にアニメーションするので、同じ結果が2回続いたら確定とする
    private var candidate: AppraisalIV?
    private var candidateCount = 0
    private var lastSent: AppraisalIV?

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
                return
            }
            if iv == candidate {
                candidateCount += 1
            } else {
                candidate = iv
                candidateCount = 1
            }
            if candidateCount >= 2 && iv != lastSent {
                lastSent = iv
                send("IV,\(iv.attack),\(iv.defense),\(iv.stamina)")
            }
        }
    }

    private func send(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }
}
