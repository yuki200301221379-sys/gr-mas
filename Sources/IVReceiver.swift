import Foundation
import Network
import ReplayKit
import SwiftUI

/// 画面収録の拡張から送られてくる個体値を受け取る（127.0.0.1:50505 のUDP）
final class IVReceiver: ObservableObject {

    @Published private(set) var status = "画面収録：停止中"

    /// 読み取り結果を受け取ったときに呼ばれる（メインスレッド）
    var onReading: ((Reading) -> Void)?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "pogoiv.receiver")

    func start() {
        guard listener == nil else { return }
        let params = NWParameters.udp
        params.requiredInterfaceType = .loopback   // 端末の外とは通信しない
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params, on: 50505)
            l.newConnectionHandler = { [weak self] conn in
                guard let self else { return }
                conn.start(queue: self.queue)
                self.receive(on: conn)
            }
            l.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state {
                    DispatchQueue.main.async {
                        self?.status = "受信エラー: \(error)"
                        self?.listener = nil
                    }
                }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            status = "受信エラー: \(error)"
        }
    }

    private func receive(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            if let data, let text = String(data: data, encoding: .utf8) {
                DispatchQueue.main.async { self?.handle(text) }
            }
            if error == nil {
                self?.receive(on: conn)
            }
        }
    }

    private func handle(_ text: String) {
        switch text {
        case "START":
            status = "画面収録：解析中"
        case "STOP":
            status = "画面収録：停止中"
        default:
            // 形式: IV<TAB>攻撃<TAB>防御<TAB>HP個体値<TAB>CP<TAB>最大HP<TAB>吹き出しの文字
            let parts = text.components(separatedBy: "\t")
            guard parts.count >= 4, parts[0] == "IV",
                  let a = Int(parts[1]), let d = Int(parts[2]), let s = Int(parts[3]) else { return }
            onReading?(Reading(
                iv: AppraisalIV(attack: a, defense: d, stamina: s),
                cp: parts.count > 4 ? Int(parts[4]) : nil,
                hp: parts.count > 5 ? Int(parts[5]) : nil,
                text: parts.count > 6 ? parts[6] : ""
            ))
        }
    }
}

/// 画面収録の開始ボタン（押すと、この拡張が選ばれた状態で収録画面が開く）
struct BroadcastPickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let view = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 56, height: 56))
        view.preferredExtension = (Bundle.main.bundleIdentifier ?? "") + ".broadcast"
        view.showsMicrophoneButton = false
        return view
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
