#!/usr/bin/env python3
"""タッチ信号の候補を、getevent の生のタッチ（正解）と突き合わせる。

使い方:
    # 1) 正解を取る（端末を USB でつないだまま。-tt が無いと getevent の出力が溜まって出てこない）
    adb shell -tt getevent -lt </dev/null | grep --line-buffered ABS_MT_TRACKING_ID \
      | perl -MTime::HiRes=time -ne '$|=1; printf("%.3f %s", time, $_)' > getevent.log
    # 2) 候補の記録を取ってくる
    adb pull .../ContextCap/<day>/touchprobe.jsonl .
    adb pull .../ContextCap/<day>/apps.jsonl .
    # 3) 突き合わせる
    python3 touch-eval.py --day 2026-12-03 getevent.log touchprobe.jsonl apps.jsonl

区間の分け方:
- 正解のジェスチャ開始（指が 0 本 → 1 本）を時刻順に並べ、GAP 秒以上空いたところで区間を割る
- 区間の間の「タッチの無い時間」が HANDSOFF_MIN 秒以上なら手放し区間とする
- 前面アプリは apps.jsonl の「その時刻以前で最も新しい行」

座標は読まない。getevent のうち ABS_MT_TRACKING_ID の行だけを使う。
"""
from __future__ import annotations

import argparse
import json
import time
from collections import defaultdict
from datetime import datetime

GAP = 8.0
HANDSOFF_MIN = 30.0
MARGIN = 1.5  # 手放し区間の両端から外す秒数（最後のタッチの余韻を数えないため）


def stem_to_epoch(day: str, stem: str) -> float:
    hms, ms = stem.split("_")
    dt = datetime.strptime(f"{day} {hms}", "%Y-%m-%d %H%M%S")
    return time.mktime(dt.timetuple()) + int(ms) / 1000


def gesture_starts(path: str) -> list[float]:
    active: dict[str, int] = defaultdict(int)
    starts = []
    for line in open(path, errors="replace"):
        parts = line.split()
        if len(parts) < 2 or "ABS_MT_TRACKING_ID" not in line:
            continue
        t = float(parts[0])
        dev = next((p for p in parts if p.startswith("/dev/input/")), "?").rstrip(":")
        value = parts[-1]
        total_before = sum(active.values())
        if value.lower() == "ffffffff":
            active[dev] = max(0, active[dev] - 1)
        else:
            active[dev] += 1
            if total_before == 0:
                starts.append(t)
    return starts


def load_probe(path: str, day: str) -> list[tuple[float, dict]]:
    rows = []
    for line in open(path):
        line = line.strip()
        if not line:
            continue
        obj = json.loads(line)
        t = stem_to_epoch(day, obj.pop("t"))
        rows.append((t, obj))
    return rows


def load_apps(path: str, day: str) -> list[tuple[float, str]]:
    rows = []
    for line in open(path):
        line = line.strip()
        if line:
            obj = json.loads(line)
            rows.append((stem_to_epoch(day, obj["t"]), obj.get("label", obj["pkg"])))
    return rows


def app_at(apps, t):
    cur = "?"
    for at, name in apps:
        if at <= t:
            cur = name
    return cur


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("getevent")
    ap.add_argument("probe")
    ap.add_argument("apps")
    ap.add_argument("--day", required=True)
    ap.add_argument("--since", type=float, default=0, help="この epoch 秒より前は見ない")
    args = ap.parse_args()

    starts = [t for t in gesture_starts(args.getevent) if t >= args.since]
    probe = [(t, c) for t, c in load_probe(args.probe, args.day) if t >= args.since - 1]
    apps = load_apps(args.apps, args.day)
    if not starts:
        raise SystemExit("正解のタッチが 0 件。getevent.log を確かめる")

    keys = sorted({k for _, c in probe for k in c if not k.startswith("probe")})

    def counts_between(a: float, b: float) -> dict[str, int]:
        out: dict[str, int] = defaultdict(int)
        for t, c in probe:
            # probe は 1 秒の桶。桶 [t, t+1) が区間に掛かれば数える
            if t + 1 > a and t < b:
                for k, v in c.items():
                    out[k] += v
        return out

    # タッチのある区間（GAP で割る）
    segments = []
    cur = [starts[0]]
    for t in starts[1:]:
        if t - cur[-1] >= GAP:
            segments.append(cur)
            cur = [t]
        else:
            cur.append(t)
    segments.append(cur)

    rows = []
    for i, seg in enumerate(segments):
        a, b = seg[0] - 0.5, seg[-1] + 1.5
        rows.append(("touch", a, b, len(seg), counts_between(a, b)))
        if i + 1 < len(segments):
            na = segments[i + 1][0]
            if na - seg[-1] >= HANDSOFF_MIN:
                ha, hb = seg[-1] + MARGIN, na - MARGIN
                rows.append(("handsoff", ha, hb, 0, counts_between(ha, hb)))

    # 1 ジェスチャごとの取りこぼし（±1 秒の桶に outA / outB が無い）
    def hit(t: float, key: str) -> bool:
        return any(k == key for pt, c in probe if pt - 1 <= t < pt + 2 for k in c)

    miss = {k: sum(1 for t in starts if not hit(t, k)) for k in ("outA", "outB")}

    head = ["kind", "start", "sec", "app", "touches"] + keys
    print("\t".join(head))
    for kind, a, b, n, c in rows:
        print("\t".join([
            kind,
            datetime.fromtimestamp(a).strftime("%H:%M:%S"),
            f"{b - a:.0f}",
            app_at(apps, a)[:16],
            str(n),
        ] + [str(c.get(k, 0)) for k in keys]))
    print(f"\n正解のジェスチャ開始 {len(starts)} 件")
    for k, m in miss.items():
        print(f"{k}: ±1 秒に記録が無かったジェスチャ {m} 件")


if __name__ == "__main__":
    main()
