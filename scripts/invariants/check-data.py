#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""実データで不変条件を確かめる。**読むだけ。** 出力は件数と id だけで、OCR の本文は出さない。

    scripts/invariants/check-data.py            # 全部
    scripts/invariants/check-data.py db         # ocr.sqlite だけ
    scripts/invariants/check-data.py files      # ~/ContextCap と Android の回収分だけ

- ocr.sqlite は `mode=ro` で開き、SQLite の backup API で一時ディレクトリに写してから、写しの方を数える。
  アプリが WAL で書き続けているので、表をまたぐ検査には 1 つの版が要る。元の DB で長い読み取りトランザクションを
  持ち続けると、アプリの書き込みのチェックポイントが進まず WAL が膨らむ（2026-12-05 に 45 分で 2.7MB → 238MB）。
  写しは記録の中身を含むので、終わったら消す（途中で止めた場合は `$TMPDIR/contextcap-inv-*` を消す）
- FTS5 の `integrity-check` は INSERT なので使わない
- 各検査は「名前 / 調べた件数 / 破れた件数」を出す。破れた件数が 0 でなければ例の id を最大 5 件出す

docs/invariants.md の各節の「実データ」の列は、この出力から書いている。
"""

import datetime as dt
import hashlib
import heapq
import shutil
import tempfile
import json
import os
import random
import re
import sqlite3
import sys
from pathlib import Path
from zoneinfo import ZoneInfo

HOME = Path.home()
DB = Path(os.environ.get("CONTEXTCAP_OCR_DB", HOME / "ContextCap-analysis" / "ocr.sqlite"))
MAC_ROOT = HOME / "ContextCap"
DAY = re.compile(r"\d{4}-\d{2}-\d{2}")
ANDROID_ROOTS = sorted((HOME / "ContextCap-analysis").glob("android-backup-*/ContextCap"))
# 回収分どうしは同じ日を含む（2026-10-04 の 48 日は 10-21 にもある）。jsonl は日ごとに新しい回収分だけを数える
ANDROID_DAYS: dict[str, Path] = {}
for _root in ANDROID_ROOTS:
    for _d in _root.iterdir():
        if _d.is_dir() and DAY.fullmatch(_d.name):
            ANDROID_DAYS[_d.name] = _d
TZ = ZoneInfo("Asia/Tokyo")
STEM = re.compile(r"\d{6}_\d{3}")
NAME = re.compile(r"(\d{6}_\d{3})(?:\.g([123]))?\.jpg")

failed = 0


def report(name: str, checked: int, bad: int, examples=()) -> None:
    global failed
    mark = "ok  " if bad == 0 else "BAD "
    if bad:
        failed += 1
    ex = f"  例: {list(examples)[:5]}" if bad and examples else ""
    print(f"{mark}{name}: 調べた {checked:,} / 破れた {bad:,}{ex}", flush=True)


def key(text: str) -> int:
    """OCRStore.key と ocr-compact.py の key: SHA-256 の先頭 8 バイトを big-endian の符号付き整数に"""
    return int.from_bytes(hashlib.sha256(text.encode()).digest()[:8], "big", signed=True)


def check_db() -> None:
    tmp = Path(tempfile.mkdtemp(prefix="contextcap-inv-"))
    try:
        snap = tmp / "ocr.sqlite"
        src = sqlite3.connect(f"file:{DB}?mode=ro", uri=True, timeout=30)
        dst = sqlite3.connect(snap)
        t0 = dt.datetime.now()
        src.backup(dst)
        src.close()
        # 写しにだけ索引を足す（D1・D2 で範囲を first_text 順に流すため）
        dst.execute("CREATE INDEX inv_runs_first ON line_runs(first_text)")
        dst.commit()
        dst.close()
        print(f"写し: {(dt.datetime.now() - t0).seconds} 秒", flush=True)
        check_snapshot(snap)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def check_snapshot(path: Path) -> None:
    con = sqlite3.connect(f"file:{path}?mode=ro", uri=True, isolation_level=None)
    con.execute("PRAGMA query_only = 1")
    con.execute("BEGIN")
    q = lambda sql, *a: con.execute(sql, a).fetchall()
    one = lambda sql, *a: con.execute(sql, a).fetchone()[0]

    n_frames, n_texts, n_lines, n_runs = (one(f"SELECT count(*) FROM {t}") for t in
                                          ("frames", "texts", "lines", "line_runs"))
    print(f"ocr.sqlite: user_version={one('PRAGMA user_version')} frames={n_frames:,} texts={n_texts:,} "
          f"lines={n_lines:,} line_runs={n_runs:,} 期間={one('SELECT min(day) FROM frames')}〜"
          f"{one('SELECT max(day) FROM frames')}")

    # D3 範囲の形
    bad = q("SELECT line_id, first_text FROM line_runs WHERE first_text > last_text LIMIT 5")
    report("D3a line_runs は first_text ≤ last_text", n_runs,
           one("SELECT count(*) FROM line_runs WHERE first_text > last_text"), bad)
    # 同じ行の範囲どうしが重ならない: 行ごとに first 順に並べ、前の last より後から始まる
    bad = one("""
        SELECT count(*) FROM (
          SELECT first_text, lag(last_text) OVER (PARTITION BY line_id ORDER BY first_text) AS prev
          FROM line_runs) WHERE prev IS NOT NULL AND first_text <= prev""")
    report("D3b 同じ行の範囲は重ならない", n_runs, bad)

    # D4 本文の id は 1 から連番（line_runs の範囲が連番を前提にしている）
    lo, hi = q("SELECT min(id), max(id) FROM texts")[0]
    report("D4a texts.id は 1 から隙間なく連番", n_texts, 0 if (lo, hi) == (1, n_texts) else 1, [(lo, hi)])
    report("D4b lines.text に重複が無い", n_lines, n_lines - one("SELECT count(DISTINCT text) FROM lines"))
    report("D4c texts.line_ids に重複が無い", n_texts, n_texts - one("SELECT count(DISTINCT line_ids) FROM texts"))
    report("D4d lines.text は改行を含まない", n_lines, one("SELECT count(*) FROM lines WHERE instr(text, char(10)) > 0"))

    # D1 健全・D2 完全。Σ(last-first+1) = Σ(本文ごとの相異なる行数) が必要条件で、
    # D3（重ならない）と D1（範囲の中は必ず含む）が成り立てば D2 と同値になる
    covered = one("SELECT sum(last_text - first_text + 1) FROM line_runs")
    pairs = one("SELECT count(*) FROM (SELECT DISTINCT t.id, j.value FROM texts t, json_each(t.line_ids) j)")
    report("D2' Σ(範囲の長さ) = Σ(本文ごとの相異なる行数)", pairs, abs(covered - pairs), [(covered, pairs)])
    # D1・D2 を全数で確かめる。本文を id 順に、範囲を first_text 順に 1 回ずつ流し、
    # 本文 t の時点で「t を含む範囲を持つ行の集合」が「t の相異なる行の集合」と等しいかを見る。
    # 等しくなければ、範囲の中に行を含まない本文がある（D1）か、どの範囲にも入らない行がある（D2）
    # 終わった範囲はヒープ（last_text 順）で本文ごとに捨てるので、開いている範囲は今の本文の行数ほどしか残らない。
    # 辞書全体を本文ごとになめると、本文数 × 開いた範囲の数になり終わらない（2026-12-05 に 45 分で止めた）
    runs = con.execute("SELECT first_text, last_text, line_id FROM line_runs INDEXED BY inv_runs_first ORDER BY first_text")
    pending = runs.fetchone()
    open_runs: dict[int, int] = {}  # line_id → last_text
    expiry: list[tuple[int, int]] = []  # (last_text, line_id)
    bad1, bad2, checked = [], [], 0
    for tid, ids in con.execute("SELECT id, line_ids FROM texts ORDER BY id"):
        while pending is not None and pending[0] <= tid:
            first, last, lid = pending
            if last >= tid:  # first < tid は本文の id に隙間があるときだけ（D4a）
                open_runs[lid] = last
                heapq.heappush(expiry, (last, lid))
            pending = runs.fetchone()
        while expiry and expiry[0][0] < tid:
            last, lid = heapq.heappop(expiry)
            if open_runs.get(lid) == last:
                del open_runs[lid]
        want = set(json.loads(ids))
        have = set(open_runs)
        checked += 1
        if have - want:
            bad1.append(tid)
        if want - have:
            bad2.append(tid)
    report("D1 範囲の中のどの本文もその行を含む（全本文）", checked, len(bad1), bad1)
    report("D2 本文のどの行も範囲に入る（全本文）", checked, len(bad2), bad2)

    # D8 参照の整合
    report("D8a frames.text_id は texts にある", n_frames, one(
        "SELECT count(*) FROM frames f WHERE text_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM texts t WHERE t.id = f.text_id)"))
    report("D8b line_runs.line_id は lines にある", n_runs, one(
        "SELECT count(*) FROM line_runs r WHERE NOT EXISTS (SELECT 1 FROM lines l WHERE l.id = r.line_id)"))
    report("D8c line_runs の範囲は texts の id の中", n_runs, one(
        "SELECT count(*) FROM line_runs WHERE first_text < 1 OR last_text > ?", n_texts))
    elems = one("SELECT count(*) FROM texts t, json_each(t.line_ids) j")
    report("D8d texts.line_ids の各要素は lines にある", elems, one(
        "SELECT count(*) FROM texts t, json_each(t.line_ids) j WHERE NOT EXISTS (SELECT 1 FROM lines l WHERE l.id = j.value)"))
    report("D8e lines_fts の文書数 = lines の行数", n_lines, abs(one("SELECT count(*) FROM lines_fts_docsize") - n_lines))

    # D5 status と text_id
    report("D5a status は ok / empty / failed のどれか", n_frames,
           one("SELECT count(*) FROM frames WHERE status NOT IN ('ok', 'empty', 'failed')"))
    report("D5b ok なら text_id がある", n_frames, one("SELECT count(*) FROM frames WHERE status = 'ok' AND text_id IS NULL"))
    bad = q("SELECT day, base FROM frames WHERE status != 'ok' AND text_id IS NOT NULL LIMIT 5")
    report("D5c ok 以外なら text_id は NULL", n_frames,
           one("SELECT count(*) FROM frames WHERE status != 'ok' AND text_id IS NOT NULL"), bad)
    bad = q("SELECT day, base, lines FROM frames WHERE status = 'empty' AND lines != 0 LIMIT 5")
    report("D5d empty なら lines = 0", n_frames, one("SELECT count(*) FROM frames WHERE status = 'empty' AND lines != 0"), bad)

    # D9 lines 列 = 本文の空でない行の数（空行はまとまりの区切り）
    empty_ids = [r[0] for r in q("SELECT id FROM lines WHERE text = ''")]
    ph = ",".join("?" * len(empty_ids)) or "NULL"
    rows = q(f"""
        SELECT f.day, count(*), sum(f.lines != (SELECT count(*) FROM json_each(t.line_ids) j WHERE j.value NOT IN ({ph})))
        FROM frames f JOIN texts t ON t.id = f.text_id WHERE f.status = 'ok' GROUP BY f.day ORDER BY f.day""", *empty_ids)
    total = sum(r[1] for r in rows)
    bad_days = [(d, b) for d, _, b in rows if b]
    report("D9 lines 列 = 本文の空でない行の数", total, sum(b for _, b in bad_days),
           [f"{d}: {b}" for d, b in bad_days[:3]] + [f"... 最後 {bad_days[-1][0]}" if bad_days else ""])
    if bad_days:
        print(f"     破れた日: {bad_days[0][0]}〜{bad_days[-1][0]}（{len(bad_days)} 日）。"
              f"破れていない最初の日以降の破れ: {sum(b for d, b in bad_days if d > bad_days[0][0])}")

    # F6 frames の day・base・ts・path・gen の整合（Asia/Tokyo で解釈）
    bad = {"path": [], "ts": [], "gen": [], "name": []}
    for day, base, gen, ts, path in con.execute("SELECT day, base, gen, ts, path FROM frames"):
        p = Path(path)
        m = NAME.fullmatch(p.name)
        if not (DAY.fullmatch(day) and STEM.fullmatch(base) and m):
            bad["name"].append((day, base))
            continue
        if p.parent.name != day or m.group(1) != base:
            bad["path"].append((day, base))
        if int(m.group(2) or 0) != gen:
            bad["gen"].append((day, base, gen))
        local = dt.datetime.strptime(f"{day} {base}", "%Y-%m-%d %H%M%S_%f").replace(tzinfo=TZ)
        if abs(local.timestamp() - ts) > 0.0005:
            bad["ts"].append((day, base, round(ts - local.timestamp(), 3)))
    report("F6a day・base・path の名前が規約どおり", n_frames, len(bad["name"]), bad["name"])
    report("F6b path の親ディレクトリ = day、path の基底名 = base", n_frames, len(bad["path"]), bad["path"])
    report("F6c path の .gN 接尾辞 = gen", n_frames, len(bad["gen"]), bad["gen"])
    report("F6d ts = day と base を Asia/Tokyo で読んだ時刻", n_frames, len(bad["ts"]), bad["ts"])

    # D7 key は SHA-256 の先頭 8 バイト（全行）。本文の key は抜き出して確かめる
    bad, n = [], 0
    for lid, k, text in con.execute("SELECT id, key, text FROM lines"):
        n += 1
        if key(text) != k:
            bad.append(lid)
    report("D7a lines.key = key(text)（全行）", n, len(bad), bad)
    bad, n = [], 0
    for tid, k in q("SELECT id, key FROM texts ORDER BY random() LIMIT 20000"):
        text = one("SELECT group_concat(l.text, char(10) ORDER BY j.key) FROM texts t, json_each(t.line_ids) j "
                   "JOIN lines l ON l.id = j.value WHERE t.id = ?", tid)
        n += 1
        if key(text) != k:
            bad.append(tid)
    report("D7b texts.key = key(本文)（2 万件を無作為抽出）", n, len(bad), bad)

    # D6 3 文字以上の語の検索（lines_fts の trigram）は、行を大文字小文字を無視して部分一致で探した結果と同じ。
    # 語は実在の行から 3〜8 文字を切り出す（本文は出さない）。全行を 1 回だけなめて 40 語をまとめて調べる
    rng = random.Random(20261205)
    terms = []
    for (text,) in q("SELECT text FROM lines WHERE length(text) >= 8 ORDER BY random() LIMIT 400"):
        if len(terms) >= 40:
            break
        n = rng.randint(3, 8)
        i = rng.randint(0, len(text) - n)
        t = text[i:i + n]
        if '"' not in t and t.strip() == t and t not in terms:
            terms.append(t)
    want = {t: set() for t in terms}
    folded = [(t, t.lower()) for t in terms]
    for lid, text in con.execute("SELECT id, text FROM lines"):
        low = text.lower()
        for t, f in folded:
            if f in low:
                want[t].add(lid)
    diffs = []
    for i, t in enumerate(terms):
        got = {r[0] for r in q("SELECT rowid FROM lines_fts WHERE lines_fts MATCH ?", '"' + t + '"')}
        if got != want[t]:
            diffs.append((i, len(got - want[t]), len(want[t] - got)))
    report(f"D6 trigram の句検索 = 大文字小文字を無視した部分一致（{len(terms)} 語・全行）", len(terms), len(diffs),
           [f"語#{i}: FTS だけ {a} 行 / 部分一致だけ {b} 行" for i, a, b in diffs])

    report("D10 PRAGMA quick_check", 1, 0 if one("PRAGMA quick_check") == "ok" else 1)
    con.execute("COMMIT")
    con.close()


def jsonl(path: Path):
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        try:
            yield json.loads(raw)
        except json.JSONDecodeError:
            yield None


def check_files() -> None:
    # F 保存形式（macOS の ~/ContextCap と Android の回収分）
    for root in [MAC_ROOT, *ANDROID_ROOTS]:
        if not root.is_dir():
            continue
        names, bad_name, bad_dir, inversions = 0, [], [], []
        for d in sorted(root.iterdir()):
            if not d.is_dir():
                continue
            if not DAY.fullmatch(d.name):
                bad_dir.append(d.name)
                continue
            for f in d.iterdir():
                if not f.name.lower().endswith(".jpg"):
                    continue
                names += 1
                if not NAME.fullmatch(f.name):
                    bad_name.append(f"{d.name}/{f.name}")
        report(f"F5 {root.relative_to(HOME)}: 日付ディレクトリ名が YYYY-MM-DD", names, len(bad_dir), bad_dir)
        report(f"F5 {root.relative_to(HOME)}: 画像の名前が HHmmss_SSS[.gN].jpg", names, len(bad_name), bad_name)

    # L1 blackouts.jsonl は日ごとに start / end が交互（macOS と Android）。日の先頭が end の日も数える
    groups = {"ContextCap（Mac）": sorted(MAC_ROOT.glob("*/blackouts.jsonl")),
              "Android の回収分（日ごとに新しい方）": sorted(d / "blackouts.jsonl" for d in ANDROID_DAYS.values()
                                                       if (d / "blackouts.jsonl").is_file())}
    for label, files in groups.items():
        lines, bad, leading_end, kinds = 0, [], 0, {}
        for f in files:
            states = [o.get("state") if o else None for o in jsonl(f)]
            lines += len(states)
            if states and states[0] == "end":
                leading_end += 1
            for a, b in zip(states, states[1:]):
                if a == b:
                    bad.append(f.parent.name)
                    kinds[a] = kinds.get(a, 0) + 1
        report(f"L1 {label}: blackouts.jsonl の start / end が日ごとに交互（{len(files)} 日）", lines, len(bad), bad)
        print(f"     続いた状態の内訳: {kinds} / 日の先頭が end の日: {leading_end}")

    # L4 gaps.jsonl（macOS のみ）: app_start で区切った中で、異常状態とそれを解く状態が交互。
    # L5 日の最初に出てくるのが解く側（その日のファイルだけでは始まりが分からない）の数
    pairs = {"sleep": "wake", "screens_off": "screens_on", "locked": "unlocked", "capture_failed": "capture_ok"}
    resolvers = {v: k for k, v in pairs.items()}
    files = sorted(MAC_ROOT.glob("*/gaps.jsonl"))
    seq = []
    for f in files:
        for o in jsonl(f):
            seq.append((f.parent.name, o))
    bad, lead, carried_late = [], 0, 0
    open_ = {}
    seen_today = {}
    for day, o in seq:
        if o is None:
            bad.append((day, "壊れた行"))
            continue
        s, reason = o.get("state"), o.get("reason")
        if s == "app_start":
            open_ = {}
            continue
        if seen_today.get("day") != day:
            seen_today = {"day": day}
        if reason == "carried over":
            if not open_.get(s):
                bad.append((day, f"続いていない {s} の書き直し"))
            if o.get("t", "") > "000500_000":
                carried_late += 1
            seen_today[s] = True
            continue
        if s in pairs:
            if open_.get(s):
                bad.append((day, f"{s} が 2 回"))
            open_[s] = True
            seen_today[s] = True
        elif s in resolvers:
            g = resolvers[s]
            if not open_.get(g):
                bad.append((day, f"{s} が先"))
            elif not seen_today.get(g):
                lead += 1
            open_[g] = False
    report(f"L4 gaps.jsonl の異常状態と解く状態が交互（app_start で区切る、{len(files)} 日）", len(seq), len(bad), bad)
    print(f"     L5 日のファイルの中に始まりが無い解く行: {lead} / 0 時 5 分より後に書かれた carried over: {carried_late}")

    # O ocr.jsonl（Android の回収分、日ごとに新しい方）: 壊れた行、同じ timeStem の重複、
    # O2 textSecuredStems ⊆ indexedStems。json.loads で読むので、製品の parseFlatObject より厳しい。
    # 2 行がつながった行は JSON として壊れるので、O2・O3 の形はここでは数えず、下で壊れた行の形を見る
    head = re.compile(r'^\{"t":"([^"]+)"')
    files = sorted(d / "ocr.jsonl" for d in ANDROID_DAYS.values() if (d / "ocr.jsonl").is_file())
    lines, broken, dup, not_indexed, shapes = 0, [], 0, 0, []
    for f in files:
        stems, indexed, secured = [], set(), set()
        for raw in f.read_text(encoding="utf-8", errors="replace").splitlines():
            lines += 1
            m = head.match(raw)
            if m:
                indexed.add(m.group(1))
            try:
                o = json.loads(raw)
            except json.JSONDecodeError:
                broken.append(f.parent.name)
                # 壊れた行の形: 1 行に何件の始まりがあるか、2 件目の前に最後に書けた欄の名前（本文は出さない）
                starts = raw.count('{"t":"')
                cut = raw.find('{"t":"', 1)
                before = raw[:cut] if cut > 0 else raw
                keys = re.findall(r'"(t|gen|w|h|bytes|lines|ms|status|text|err)":', before)
                shapes.append((f.parent.name, starts, keys[-1] if keys else None, len(raw)))
                continue
            stems.append(o.get("t"))
            if o.get("status") in ("ok", "empty"):
                secured.add(o.get("t"))
        dup += len(stems) - len(set(stems))
        not_indexed += len(secured - indexed)
    report(f"O2 Android の回収分: 文字が確定した stem は読んだ stem に含まれる（{len(files)} 日、JSON として読めた行）",
           lines, not_indexed)
    print(f"     壊れた行: {len(broken)} / 同じ timeStem の重複行: {dup}")
    for day, starts, last_key, n in shapes:
        print(f"     壊れた行の形: {day} 始まり {starts} 件 / 2 件目の前に最後に書けた欄 {last_key} / 長さ {n}")

    # L6 apps.jsonl は追記順に時刻が進む（AppUsageIndex は並べ直すので必須ではない。成り立つかだけ見る）
    files = sorted(d / "apps.jsonl" for d in ANDROID_DAYS.values() if (d / "apps.jsonl").is_file())
    n, back = 0, 0
    for f in files:
        ts = [o.get("t") for o in jsonl(f) if o]
        n += len(ts)
        back += sum(1 for a, b in zip(ts, ts[1:]) if b < a)
    report(f"L6 Android の回収分: apps.jsonl の t が追記順に増える（{len(files)} 日）", n, back)


if __name__ == "__main__":
    what = sys.argv[1:] or ["db", "files"]
    if "files" in what:
        check_files()
    if "db" in what:
        check_db()
    print("破れた検査の数:", failed)
