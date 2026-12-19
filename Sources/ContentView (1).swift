import SwiftUI
import PhotosUI

/// メイン画面。
/// 使い方：①「PiP開始」 ②画面収録ボタンで収録開始 ③ポケGOで鑑定画面を開く
/// iOS 16以降
struct ContentView: View {
    @StateObject private var pip = PiPOverlayController()
    @StateObject private var receiver = IVReceiver()
    @StateObject private var engine = PvPEngine()
    @AppStorage("bestBuddy") private var bestBuddy = false   // 相棒ブースト（Lv51）で計算するか
    @State private var lastReading: Reading?
    @Environment(\.scenePhase) private var scenePhase

    @State private var pickedItem: PhotosPickerItem?
    @State private var resultText = "まだ読み取っていません"
    @State private var debugText = ""

    private let analyzer = AppraisalBarAnalyzer()

    var body: some View {
        VStack(spacing: 16) {
            // PiPの元になるレイヤー。画面に表示されていないとPiPを開始できない
            PiPLayerHost(displayLayer: pip.displayLayer)
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 12))

            HStack(spacing: 12) {
                Button(pip.isActive ? "PiP停止" : "① PiP開始") {
                    pip.isActive ? pip.stop() : pip.start()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!pip.isPossible && !pip.isActive)

                Button("テスト表示") {
                    show(Reading(iv: AppraisalIV(attack: .random(in: 0...15),
                                                 defense: .random(in: 0...15),
                                                 stamina: .random(in: 0...15)),
                                 cp: nil, hp: nil, text: "このマリルリは"))
                }
                .buttonStyle(.bordered)
            }

            // 画面収録
            HStack(spacing: 12) {
                BroadcastPickerButton()
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(Color.red.opacity(0.15)))
                VStack(alignment: .leading, spacing: 4) {
                    Text("② 画面収録（左のボタン）")
                        .font(.subheadline.bold())
                    Text(receiver.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal)

            Toggle("相棒ブースト（Lv51まで）で計算", isOn: $bestBuddy)
                .padding(.horizontal)

            Text(resultText)
                .font(.body.monospacedDigit())
                .multilineTextAlignment(.center)
            if engine.dex == nil {
                Text("ポケモンデータを読み込めませんでした")
                    .font(.caption).foregroundStyle(.red)
            }

            Divider()

            PhotosPicker("スクショから読み取る（確認用）", selection: $pickedItem, matching: .images)
                .buttonStyle(.bordered)

            ScrollView {
                Text(debugText)
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .onAppear {
            receiver.onReading = { reading in show(reading) }
            receiver.start()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { receiver.start() } // 止まっていたら再開
        }
        .onChange(of: bestBuddy) { _ in
            if let r = lastReading { show(r) }   // 切り替えたら今の個体を計算し直す
        }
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
            let text = ScreenTextReader.read(cgImage: image)
            show(Reading(iv: iv, cp: text?.cp, hp: text?.hp, text: text?.bubble ?? ""))
            let cpText: String = text?.cp.map { String($0) } ?? "?"
            let hpText: String = text?.hp.map { String($0) } ?? "?"
            let bubbleText: String = text?.bubble ?? ""
            var debug = "OCR  CP: " + cpText + "  HP: " + hpText + "\n"
            debug += "吹き出し: " + bubbleText + "\n\n"
            debug += describe(analyzer.lastDebug)
            debugText = debug
        } catch {
            resultText = "\(error)"
            pip.show(title: "個体値", lines: ["読み取り失敗"])
            debugText = describe(analyzer.lastDebug)
        }
    }

    private func show(_ reading: Reading) {
        lastReading = reading
        let summary = PvPSummaryBuilder.build(reading, dex: engine.dex, ranker: engine.ranker,
                                              maxLevel: bestBuddy ? 51 : 50)
        resultText = ([summary.title] + summary.lines).joined(separator: "\n")
        pip.show(title: summary.title, lines: summary.lines)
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

/// ポケモンデータと順位計算（起動時に1回だけ読み込む）
final class PvPEngine: ObservableObject {
    let dex = PokeDex.load()
    let ranker = PvPRanker()
}
