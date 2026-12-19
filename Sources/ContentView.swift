import SwiftUI
import PhotosUI

/// 動作確認用の画面。
/// 1. 鑑定画面のスクショを選ぶ → バーを解析して小窓に表示
/// 2. 「PiP開始」→ ホームに戻っても小窓が残ることを確認
/// iOS 16以降（PhotosPickerを使うため）
struct ContentView: View {
    @StateObject private var pip = PiPOverlayController()
    @State private var pickedItem: PhotosPickerItem?
    @State private var resultText = "スクショを選んでください"
    @State private var debugText = ""

    private let analyzer = AppraisalBarAnalyzer()

    var body: some View {
        VStack(spacing: 16) {
            // PiPの元になるレイヤー。画面に表示されていないとPiPを開始できない
            PiPLayerHost(displayLayer: pip.displayLayer)
                .frame(height: 120)
                .clipShape(RoundedRectangle(cornerRadius: 12))

            HStack {
                Button(pip.isActive ? "PiP停止" : "PiP開始") {
                    pip.isActive ? pip.stop() : pip.start()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!pip.isPossible && !pip.isActive)

                Button("テスト表示") {
                    let iv = AppraisalIV(attack: .random(in: 0...15),
                                         defense: .random(in: 0...15),
                                         stamina: .random(in: 0...15))
                    showInPiP(iv)
                }
                .buttonStyle(.bordered)
            }

            PhotosPicker("鑑定画面のスクショを選ぶ", selection: $pickedItem, matching: .images)
                .buttonStyle(.bordered)

            Text(resultText).font(.title3.monospacedDigit())
            ScrollView {
                Text(debugText)
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .onChange(of: pickedItem) { item in
            Task { await analyzePicked(item) }
        }
    }

    private func analyzePicked(_ item: PhotosPickerItem?) async {
        guard let item,
              let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data)?.cgImage else {
            resultText = "画像を読み込めませんでした"
            return
        }
        do {
            let iv = try analyzer.analyze(image)
            showInPiP(iv)
        } catch {
            resultText = "\(error)"
            pip.show(title: "個体値", lines: ["読み取り失敗"])
        }
        debugText = describe(analyzer.lastDebug)
    }

    private func showInPiP(_ iv: AppraisalIV) {
        let line1 = "\(iv.attack) / \(iv.defense) / \(iv.stamina)"
        let line2 = String(format: "%.1f%%", iv.percent)
        resultText = "攻撃 \(iv.attack) / 防御 \(iv.defense) / HP \(iv.stamina)（\(line2)）"
        pip.show(title: "個体値", lines: [line1, line2])
    }

    private func describe(_ d: AppraisalBarAnalyzer.DebugInfo?) -> String {
        guard let d else { return "" }
        var s = "解析サイズ: \(d.imageWidth)x\(d.imageHeight)\n"
        s += "バー候補 \(d.allBands.count) 本:\n"
        for b in d.allBands {
            s += "  y=\(b.top)-\(b.bottom) x=\(b.start)-\(b.end)\n"
        }
        if !d.ratios.isEmpty {
            s += "塗り割合: " + d.ratios.map { String(format: "%.3f", $0) }.joined(separator: ", ")
        }
        return s
    }
}
