#!/usr/bin/env python3
"""GitHub Actions のビルド時に実行し、アプリに同梱するポケモンデータ (pokedata.json) を作る。

- 種族値・進化先: PvPoke のゲームマスター (github.com/pvpoke/pvpoke)
- 日本語名:       PokeAPI の CSV (github.com/PokeAPI/pokeapi)

使い方: python3 build_pokedata.py Sources/pokedata.json
"""
import csv
import io
import json
import sys
import urllib.request

PVPOKE_URLS = [
    "https://raw.githubusercontent.com/pvpoke/pvpoke/master/src/data/gamemaster/pokemon.json",
    "https://raw.githubusercontent.com/pvpoke/pvpoke/master/src/data/gamemaster.json",
    "https://raw.githubusercontent.com/pvpoke/pvpoke/master/src/data/gamemaster.min.json",
]
NAMES_URL = ("https://raw.githubusercontent.com/PokeAPI/pokeapi/master/"
             "data/v2/csv/pokemon_species_names.csv")

FORM_JA = {
    "Alolan": "アローラ", "Galarian": "ガラル", "Hisuian": "ヒスイ", "Paldean": "パルデア",
    "Origin": "オリジン", "Altered": "アナザー", "Therian": "れいじゅう", "Incarnate": "けしん",
    "Attack": "アタック", "Defense": "ディフェンス", "Speed": "スピード", "Normal": "ノーマル",
    "Armored": "アーマード", "Average": "ふつう", "Small": "ちいさい", "Large": "おおきい",
    "Super": "とくだい", "Black": "ブラック", "White": "ホワイト", "Crowned Sword": "けんのおう",
    "Crowned Shield": "たてのおう", "Hero": "ナイーブ", "Midday": "まひる", "Midnight": "まよなか",
    "Dusk": "たそがれ", "Dawn Wings": "あかつきのつばさ", "Dusk Mane": "たそがれのたてがみ",
}


def fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": "pogoiv-build"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def load_pvpoke():
    last_error = None
    for url in PVPOKE_URLS:
        try:
            data = json.loads(fetch(url))
            if isinstance(data, dict):
                data = data.get("pokemon", [])
            if isinstance(data, list) and len(data) > 500:
                print(f"PvPoke: {url} ({len(data)} 件)")
                return data
        except Exception as e:  # 次のURLを試す
            last_error = e
    sys.exit(f"PvPoke のデータを取得できませんでした: {last_error}")


def load_japanese_names():
    text = fetch(NAMES_URL).decode("utf-8")
    katakana, kanji = {}, {}
    for row in csv.DictReader(io.StringIO(text)):
        dex = int(row["pokemon_species_id"])
        if row["local_language_id"] == "1":      # ja-Hrkt（カタカナ表記。ゲーム内と同じ）
            katakana[dex] = row["name"]
        elif row["local_language_id"] == "11":   # ja
            kanji[dex] = row["name"]
    names = dict(kanji)
    names.update(katakana)
    print(f"日本語名: {len(names)} 件")
    return names


def form_label(species_name):
    if "(" not in species_name:
        return ""
    inner = species_name[species_name.index("(") + 1:species_name.rindex(")")]
    return FORM_JA.get(inner, inner)


def main(out_path):
    pokemon = load_pvpoke()
    names = load_japanese_names()

    entries, seen = [], set()
    for p in pokemon:
        sid = p.get("speciesId", "")
        tags = p.get("tags", []) or []
        if (sid.endswith("_shadow") or "_mega" in sid or "_primal" in sid
                or "shadow" in tags or "mega" in tags):
            continue
        dex = p.get("dex")
        stats = p.get("baseStats") or {}
        if dex not in names or not stats:
            continue
        form = form_label(p.get("speciesName", ""))
        key = (dex, form)
        if key in seen:
            continue
        seen.add(key)
        family = p.get("family") or {}
        entries.append({
            "id": sid,
            "name": names[dex],
            "form": form,
            "dex": dex,
            "atk": int(stats["atk"]),
            "def": int(stats["def"]),
            "hp": int(stats["hp"]),
            "evo": family.get("evolutions", []) or [],
        })

    ids = {e["id"] for e in entries}
    for e in entries:
        e["evo"] = [x for x in e["evo"] if x in ids]

    with open(out_path, "w", encoding="utf-8") as f:
        json.dump({"pokemon": entries}, f, ensure_ascii=False, separators=(",", ":"))
    print(f"{out_path} に {len(entries)} 件を書き出しました")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "Sources/pokedata.json")
