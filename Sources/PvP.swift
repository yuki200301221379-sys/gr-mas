import Foundation

// MARK: - ポケモンデータ

struct PokemonEntry: Decodable, Hashable {
    let id: String
    let name: String   // 日本語名（カタカナ）
    let form: String   // 「アローラ」など。通常は空
    let dex: Int
    let atk: Int
    let def: Int
    let hp: Int
    let evo: [String]

    var displayName: String { form.isEmpty ? name : "\(name)(\(form))" }
}

final class PokeDex {
    let byId: [String: PokemonEntry]
    private let parentOf: [String: String]          // 進化前
    private let byName: [String: [PokemonEntry]]   // 正規化した名前 → フォルム違いを含む一覧
    private let namesLongestFirst: [String]

    init(entries: [PokemonEntry]) {
        var ids: [String: PokemonEntry] = [:]
        var names: [String: [PokemonEntry]] = [:]
        var parents: [String: String] = [:]
        for e in entries {
            ids[e.id] = e
            names[Self.normalize(e.name), default: []].append(e)
            for child in e.evo where parents[child] == nil { parents[child] = e.id }
        }
        byId = ids
        parentOf = parents
        byName = names
        namesLongestFirst = names.keys.sorted { $0.count > $1.count }
    }

    /// アプリに同梱した pokedata.json を読み込む（ビルド時に自動生成）
    static func load() -> PokeDex? {
        struct File: Decodable { let pokemon: [PokemonEntry] }
        guard let url = Bundle.main.url(forResource: "pokedata", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        return PokeDex(entries: file.pokemon)
    }

    /// 吹き出しの文字（「このドドゲザンは〜」）からポケモンを探す。フォルム違いは複数返す
    func findSpecies(in text: String) -> [PokemonEntry] {
        let t = Self.normalize(text)
        var found: [PokemonEntry] = []
        if let r = t.range(of: "コノ") {
            let after = t[r.upperBound...]
            if let name = namesLongestFirst.first(where: { after.hasPrefix($0) }) {
                found = byName[name] ?? []
            }
        }
        if found.isEmpty,
           let name = namesLongestFirst.first(where: { $0.count >= 2 && t.contains($0) }) {
            found = byName[name] ?? []
        }
        return Self.filterByGender(found, rawText: text)
    }

    /// ニドラン♂／♀は記号を外して同じ名前として探し、文字に♂か♀が読めていれば絞り込む。
    /// 読めなければ候補を両方残し、あとでCP・HPが合う方を選ぶ
    private static func filterByGender(_ entries: [PokemonEntry], rawText: String) -> [PokemonEntry] {
        guard entries.contains(where: { $0.name.contains("♂") || $0.name.contains("♀") }) else {
            return entries
        }
        let symbol: String? = rawText.contains("♀") ? "♀" : (rawText.contains("♂") ? "♂" : nil)
        guard let symbol else { return entries }
        let filtered = entries.filter { $0.name.contains(symbol) }
        return filtered.isEmpty ? entries : filtered
    }

    /// 進化前がいるか（＝中間進化 or 最終進化）
    func hasParent(_ p: PokemonEntry) -> Bool { parentOf[p.id] != nil }

    /// from から to までの進化の道筋（from と to を含む）
    func evolutionPath(from: PokemonEntry, to: PokemonEntry) -> [PokemonEntry] {
        var path = [to]
        var cur = to
        while cur.id != from.id, let pid = parentOf[cur.id], let parent = byId[pid] {
            path.insert(parent, at: 0)
            cur = parent
        }
        return path.first?.id == from.id ? path : [from, to]
    }

    /// 最終進化形（進化しないならそのまま）
    func finalEvolutions(of p: PokemonEntry) -> [PokemonEntry] {
        var result: [PokemonEntry] = []
        var visited: Set<String> = []
        func walk(_ e: PokemonEntry) {
            guard visited.insert(e.id).inserted else { return }
            let next = e.evo.compactMap { byId[$0] }
            if next.isEmpty { result.append(e) } else { next.forEach(walk) }
        }
        walk(p)
        return result
    }

    /// OCRの読み間違いを吸収するための正規化（ひらがな→カタカナ、似た漢字→カタカナ）
    static func normalize(_ s: String) -> String {
        let kata = s.applyingTransform(.hiraganaToKatakana, reverse: false) ?? s
        let map: [Character: Character] = [
            "口": "ロ", "工": "エ", "力": "カ", "夕": "タ", "卜": "ト", "二": "ニ",
            "一": "ー", "－": "ー", "―": "ー", "‐": "ー", "-": "ー", "~": "ー",
            "２": "2", "Ｚ": "Z", "ｚ": "Z", "z": "Z"
        ]
        // ♂♀やコロンはOCRで読み間違えやすいので名前の比較から外す
        let removed: Set<Character> = ["♂", "♀", "：", ":", "・", "."]
        return String(kata.compactMap { ch -> Character? in
            if ch.isWhitespace || removed.contains(ch) { return nil }
            return map[ch] ?? ch
        })
    }
}

// MARK: - PvP順位の計算

struct LeagueRank {
    let rank: Int
    let total: Int
    let percent: Double   // 1位のステータス積に対する割合
    let level: Double
    let cp: Int
    let attack: Double    // リーグ上限まで強化したときの攻撃実数値
}

final class PvPRanker {

    /// レベル1〜51（0.5刻み）のCP補正値
    static let cpmTable: [(level: Double, cpm: Double)] = {
        let whole: [Double] = [
            0.094, 0.16639787, 0.21573247, 0.25572005, 0.29024988, 0.3210876, 0.34921268, 0.37523559,
            0.39956728, 0.42250001, 0.44310755, 0.46279839, 0.48168495, 0.49985844, 0.51739395,
            0.53435433, 0.55079269, 0.56675452, 0.58227891, 0.59740001, 0.61215729, 0.62656713,
            0.64065295, 0.65443563, 0.667934, 0.68116492, 0.69414365, 0.70688421, 0.71939909,
            0.7317, 0.73776948, 0.74378943, 0.74976104, 0.75568551, 0.76156384, 0.76739717,
            0.7731865, 0.77893275, 0.78463697, 0.79030001, 0.79530001, 0.8003, 0.8053, 0.81029999,
            0.81529999, 0.82029999, 0.82529999, 0.83029999, 0.83529999, 0.84029999, 0.84529999
        ]
        var table: [(Double, Double)] = []
        for (i, c) in whole.enumerated() {
            table.append((Double(i + 1), c))
            if i + 1 < whole.count {
                let next = whole[i + 1]
                table.append((Double(i + 1) + 0.5, ((c * c + next * next) / 2).squareRoot()))
            }
        }
        return table
    }()

    static func cp(_ p: PokemonEntry, _ a: Int, _ d: Int, _ s: Int, cpm: Double) -> Int {
        let v = Double(p.atk + a) * Double(p.def + d).squareRoot()
            * Double(p.hp + s).squareRoot() * cpm * cpm / 10
        return max(10, Int(v))
    }

    static func hp(_ p: PokemonEntry, _ s: Int, cpm: Double) -> Int {
        max(10, Int(Double(p.hp + s) * cpm))
    }

    /// CP・HPから考えられる現在のレベル（分かっている方だけで絞り込む）
    static func possibleLevels(_ p: PokemonEntry, iv: AppraisalIV, cp: Int?, hp: Int?) -> [Double] {
        guard cp != nil || hp != nil else { return [] }
        var result: [Double] = []
        for lv in cpmTable {
            if let cp, Self.cp(p, iv.attack, iv.defense, iv.stamina, cpm: lv.cpm) != cp { continue }
            if let hp, Self.hp(p, iv.stamina, cpm: lv.cpm) != hp { continue }
            result.append(lv.level)
        }
        return result
    }

    private var cache: [String: [LeagueRank?]] = [:]

    /// 指定リーグ（CP上限）での順位。maxLevel は上限レベル（相棒ブーストなしなら50）
    func rank(_ p: PokemonEntry, iv: AppraisalIV, cap: Int, maxLevel: Double = 50) -> LeagueRank? {
        let key = "\(p.id)-\(cap)-\(maxLevel)"
        if cache[key] == nil { cache[key] = buildTable(p, cap: cap, maxLevel: maxLevel) }
        return cache[key]![iv.attack * 256 + iv.defense * 16 + iv.stamina]
    }

    private func buildTable(_ p: PokemonEntry, cap: Int, maxLevel: Double) -> [LeagueRank?] {
        struct Item { let index: Int; let product: Double; let level: Double; let cp: Int; let attack: Double }
        var items: [Item] = []
        let levels = Self.cpmTable.filter { $0.level <= maxLevel }

        for a in 0...15 { for d in 0...15 { for s in 0...15 {
            var best: (level: Double, cpm: Double, cp: Int)?
            for lv in levels {
                let c = Self.cp(p, a, d, s, cpm: lv.cpm)
                if c > cap { break }
                best = (lv.level, lv.cpm, c)
            }
            guard let b = best else { continue }
            let product = Double(p.atk + a) * b.cpm * Double(p.def + d) * b.cpm
                * Double(Self.hp(p, s, cpm: b.cpm))
            items.append(Item(index: a * 256 + d * 16 + s, product: product, level: b.level, cp: b.cp,
                              attack: Double(p.atk + a) * b.cpm))
        }}}

        items.sort { $0.product > $1.product }
        var table = [LeagueRank?](repeating: nil, count: 4096)
        guard let top = items.first?.product else { return table }
        for (i, item) in items.enumerated() {
            table[item.index] = LeagueRank(rank: i + 1, total: items.count,
                                           percent: item.product / top * 100,
                                           level: item.level, cp: item.cp, attack: item.attack)
        }
        return table
    }
}

// MARK: - 小窓に出す内容

struct Reading {
    var iv: AppraisalIV
    var cp: Int?
    var hp: Int?
    var text: String
    var pending = false   // 文字の読み取り待ち
}

struct PvPSummary {
    var title: String
    var lines: [String]
}

enum PvPSummaryBuilder {
    static let leagues: [(label: String, cap: Int)] = [("SL", 1500), ("HL", 2500)]

    /// maxLevel: 50（通常）か 51（相棒ブースト）
    static func build(_ r: Reading, dex: PokeDex?, ranker: PvPRanker, maxLevel: Double = 50) -> PvPSummary {
        let ivText = "\(r.iv.attack)/\(r.iv.defense)/\(r.iv.stamina)"
            + (maxLevel > 50 ? " L51" : "")

        let unknown = PvPSummary(title: "個体値 \(ivText)",
                                 lines: ["種類を読み取れず"])
        if r.pending { return PvPSummary(title: "個体値 \(ivText)", lines: ["種類を読み取り中…"]) }
        guard let dex else { return unknown }
        let forms = dex.findSpecies(in: r.text)
        guard !forms.isEmpty else { return unknown }

        // フォルム違い（アローラなど）はCP・HPが合うものを選ぶ。
        // 小窓でCPが隠れていてもHPだけで絞り込む。レベルは候補の中で一番低いものを使う
        let current: PokemonEntry
        var currentLevel: Double?
        if let match = forms.first(where: {
            !PvPRanker.possibleLevels($0, iv: r.iv, cp: r.cp, hp: r.hp).isEmpty
        }) {
            current = match
            currentLevel = PvPRanker.possibleLevels(match, iv: r.iv, cp: r.cp, hp: r.hp).min()
        } else {
            current = forms.first(where: { $0.form.isEmpty }) ?? forms[0]
        }

        // 進化先：分岐する場合はSLの順位が一番良い最終進化を選ぶ
        let finals = dex.finalEvolutions(of: current)
        let best = finals.max { a, b in
            (ranker.rank(a, iv: r.iv, cap: 1500, maxLevel: maxLevel)?.percent ?? 0)
                < (ranker.rank(b, iv: r.iv, cap: 1500, maxLevel: maxLevel)?.percent ?? 0)
        } ?? current

        // 表示する種類：
        //  ・進化しない → そのポケモン
        //  ・1進化で最終（例：グレッグル→ドクロッグ）→ 進化前と最終の両方
        //  ・2進化（例：メリープ→モココ→デンリュウ）→ たねは除いて中間と最終
        //  ・中間進化を鑑定した場合 → 中間と最終
        let path = dex.evolutionPath(from: current, to: best)
        var targets = Array(path.dropFirst())
        if targets.isEmpty || path.count == 2 || dex.hasParent(current) {
            targets.insert(current, at: 0)
        }

        var lines: [String] = []
        for target in targets {
            for league in leagues {
                let head = "\(league.label) \(target.displayName)"
                if let lv = currentLevel,
                   let cpm = PvPRanker.cpmTable.first(where: { $0.level == lv })?.cpm,
                   PvPRanker.cp(target, r.iv.attack, r.iv.defense, r.iv.stamina, cpm: cpm) > league.cap {
                    lines.append("\(head) CP超過")
                } else if let rank = ranker.rank(target, iv: r.iv, cap: league.cap, maxLevel: maxLevel) {
                    lines.append(String(format: "%@ %d位 攻%.2f", head, rank.rank, rank.attack))
                } else {
                    lines.append("\(head) 対象外")
                }
            }
        }

        return PvPSummary(title: "\(current.displayName) \(ivText)", lines: lines)
    }

    static func formatLevel(_ lv: Double) -> String {
        lv.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(lv)) : String(lv)
    }
}
