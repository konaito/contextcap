#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""screentime.py を合成データで走らせ、答えの分かっている値が出るかを確かめる。

    ./scripts/screentime-check.py

実データは使わない（一時ディレクトリに作って消す）。確かめること:
- 時計アプリの行と、その直後の戻り 1 行を操作に数えない
- 操作から --idle 秒を画面ONの区間で切る。合成は和集合で、重なりを 2 回数えない
- 日付をまたぐ空白を睡眠として拾い、終わった日の行に出す
- 単発の操作は睡眠の空白を割らない（--count-lone で割る）
"""

import json
import sqlite3
import subprocess
import sys
import tempfile
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent


def stem(dt: datetime) -> str:
    return dt.strftime("%H%M%S_") + f"{dt.microsecond // 1000:03d}"


def build(root: Path) -> None:
    andr = root / "android"
    shots: dict[str, list[str]] = {}
    apps: dict[str, list[dict]] = {}

    def screen(day: str, h0: int, m0: int, minutes: int) -> None:
        for i in range(minutes * 6):  # 10 秒おき
            dt = datetime.strptime(f"{day} {h0:02d}:{m0:02d}", "%Y-%m-%d %H:%M").timestamp() + i * 10
            shots.setdefault(day, []).append(stem(datetime.fromtimestamp(dt)))

    def app(day: str, hhmmss: str, pkg: str) -> None:
        apps.setdefault(day, []).append({"t": f"{hhmmss}_000", "pkg": pkg})

    # 1 日目の夜: 23:00〜23:10 画面ON、23:00 と 23:02 に切り替え（2 回 = かたまり）
    screen("2026-01-01", 23, 0, 10)
    app("2026-01-01", "230000", "app.a")
    app("2026-01-01", "230200", "app.b")
    # 2 日目: 03:00 に単発の操作（睡眠を割らない）
    screen("2026-01-02", 3, 0, 1)
    app("2026-01-02", "030000", "app.c")
    # 07:00 目覚まし → 07:10 自動で戻る（どちらも数えない）
    screen("2026-01-02", 7, 0, 11)
    app("2026-01-02", "070000", "com.google.android.deskclock")
    app("2026-01-02", "071000", "app.launcher")
    # 08:00〜08:30 画面ON。08:00 と 08:01 と 08:20 に切り替え
    screen("2026-01-02", 8, 0, 30)
    app("2026-01-02", "080000", "app.a")
    app("2026-01-02", "080100", "app.b")
    app("2026-01-02", "082000", "app.a")
    for day in sorted(set(shots) | set(apps)):
        d = andr / day
        d.mkdir(parents=True)
        (d / "ocr.jsonl").write_text("".join(json.dumps({"t": t, "status": "ok"}) + "\n" for t in shots.get(day, [])))
        (d / "apps.jsonl").write_text("".join(json.dumps(o) + "\n" for o in apps.get(day, [])))

    # PC: 2 日目 08:03:00〜08:09:55 に撮影、08:03 と 08:05 にキー
    db = root / "ocr.sqlite"
    con = sqlite3.connect(db)
    con.execute("CREATE TABLE frames (day TEXT, base TEXT, ts REAL, status TEXT)")
    for day in ["2026-01-01", "2026-01-02"]:
        t0 = datetime.strptime(f"{day} 08:03", "%Y-%m-%d %H:%M").timestamp()
        for i in range(84):
            t = t0 + i * 5
            con.execute("INSERT INTO frames VALUES (?,?,?,?)", (day, stem(datetime.fromtimestamp(t)), t, "ok"))
    con.commit()
    con.close()
    for day in ["2026-01-01", "2026-01-02"]:
        k = root / "mac" / day
        k.mkdir(parents=True)
        k.joinpath("keys.jsonl").write_text(
            json.dumps({"t": "080300_000", "key": "a"}) + "\n" + json.dumps({"t": "080500_000", "key": "b"}) + "\n")


def run(root: Path, *extra: str) -> dict[str, list[str]]:
    out = subprocess.run(
        [sys.executable, str(HERE / "screentime.py"), "--android", str(root / "android"),
         "--mac-db", str(root / "ocr.sqlite"), "--mac-root", str(root / "mac"), *extra],
        capture_output=True, text=True, check=True).stdout
    rows = {}
    for line in out.splitlines():
        if line.startswith("2026-01-0"):
            rows[line.split()[0]] = line.split()[1:]
    return rows, out


def main() -> int:
    fails = 0

    def check(name: str, got, want) -> None:
        nonlocal fails
        ok = got == want
        fails += not ok
        print(f"{'ok  ' if ok else 'FAIL'} {name}: {got!r}" + ("" if ok else f" （期待 {want!r}）"))

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        build(root)
        rows, out = run(root, "--idle", "300")
        r = rows["2026-01-02"]
        # 列: 就寝 起床 睡眠 (画面ON) スマホ操作 (画面ON) PC操作 (画面ON) 合成操作 (画面ON)
        check("就寝は前日 23:02（03:00 の単発は割らない）", r[0], "前日23:02")
        check("起床は 08:00（07:00 の時計と 07:10 の戻りは数えない）", r[1].rstrip("*"), "08:00")
        check("睡眠の長さ", r[2], "8:58")
        # スマホ: 03:00 の単発 [03:00,03:01] + 08:00〜08:06 + 08:20〜08:25 = 1+6+5 = 12 分
        check("スマホ操作（画面ONで切る）", r[4].rstrip("~"), "0:12")
        # PC: キー 08:03, 08:05 → [08:03, 08:10]、撮影は 08:03〜08:10:00 → 7 分
        check("PC 操作（キー）", r[6].rstrip("~"), "0:07")
        # 合成: [03:00,03:01] ∪ [08:00,08:10] ∪ [08:20,08:25] = 1+10+5 = 16 分（重なりは 1 回）
        check("合成操作（和集合）", r[8].rstrip("~"), "0:16")
        rows, _ = run(root, "--idle", "300", "--count-lone")
        check("--count-lone で 03:00 が睡眠を割る", rows["2026-01-02"][0], "03:00")
        # 単発も数えると、時計の直後の戻り（07:10）を数えていたら起床が 07:10 になる
        check("--count-lone でも起床は 08:00", rows["2026-01-02"][1].rstrip("*"), "08:00")
    print("全部通った" if not fails else f"{fails} 件失敗")
    return 1 if fails else 0


if __name__ == "__main__":
    raise SystemExit(main())
