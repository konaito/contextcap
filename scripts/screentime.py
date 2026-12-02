#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""スマホ（Android）と PC（macOS）の記録から、日ごとの使用時間と就寝・起床の時刻を推定する。

    ./scripts/screentime.py                         # 既定の入力を全部読む
    ./scripts/screentime.py --since 2026-10-01 --idle 180
    ./scripts/screentime.py --warnings all          # 警告を省略せずに出す

数え方は 2 層に分けてある。

1. 機器ごとの「操作した時刻の列」（`load_android` / `load_mac` が返す `Device.events`）と、
   「画面が点いて撮影できていた区間」（`Device.on`、使用時間の上限）。
   Android の触った信号や macOS のマウスの記録が増えたら、この 2 関数で `events` に足す。
   下の集計と睡眠の判定は events と on しか見ない。
2. 集計: 操作の後 `--idle` 秒までを使用中とみなし、画面ONの区間で切って、日ごとに足す。
   合成は両機器の和集合（重なりは 1 回）。睡眠は両機器の操作を 1 本の時間軸に並べた空白から探す。

操作とみなす信号（2026-12-03 時点で記録にあるもの）:
- Android: 前面アプリの切り替え（apps.jsonl）。指で操作しないと起きないので操作とみなす。
  ただし時計アプリ（目覚まし）が前に出た行と、その直後の 1 行（止めた・自動で消えた戻り）は外す。
  2026-08-20 以前の `com.android.systemui` は通知が出ただけでも記録されていたので外す。
  同じアプリの中でのスクロール・自動再生は切り替えが起きないので数えられない（使用時間は下に偏る）
- macOS: キー入力（keys.jsonl、2026-09-30 から）。それより前の日は撮影できた時刻で代用する。
  撮影は最後の入力の後も画面が消えるまで続くので、撮影時刻は上限として別の列に出す
"""

import argparse
import bisect
import json
import sqlite3
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path

ANALYSIS = Path.home() / "ContextCap-analysis"
MAC_ROOT = Path.home() / "ContextCap"

# 目覚ましで操作なしに前へ出るアプリ
ALARM_PKGS = {"com.google.android.deskclock", "com.android.deskclock"}
# 時計アプリの直後の行を外す範囲。自動停止は鳴ってから約 10 分（実データ 08:00:10 → 08:10:09 など）
ALARM_RETURN_SEC = 15 * 60
# OverlayPackages の修正前は通知やステータスバーが出ただけで記録されていた
OVERLAY_PKGS = {"com.android.systemui"}

ANDROID_FRAME_SEC = 10  # 撮影間隔。1 枚がこの秒数ぶん画面が点いていたとみなす
MAC_FRAME_SEC = 5
JOIN_SEC = 30  # 撮影の間がこれ以下なら同じ画面ONの区間
GAP_FLOOR_H = 1.0  # 睡眠の候補にする空白の最短。これより短い空白しかない日は「—」
ON_IN_GAP_MIN = 30  # 空白の中でこれ以上画面が点いていたら警告（PC は最後の入力の後しばらく撮れ続けるため 30 分）
NIGHT_END_H = 15  # この時刻以降に終わる空白は昼の空白として、夜の空白より後回しにする


def stem_to_ts(day: str, base: str) -> float:
    """`2026-08-19` + `013024_995` → epoch 秒（端末のローカル時刻＝実行機と同じ前提）。"""
    return datetime.strptime(f"{day} {base[0:6]}{base[7:10]}", "%Y-%m-%d %H%M%S%f").timestamp()


def read_jsonl(path: Path, bad: list[str]) -> list[dict]:
    out: list[dict] = []
    if not path.is_file():
        return out
    with path.open(encoding="utf-8", errors="replace") as fh:
        for i, line in enumerate(fh, 1):
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except Exception:  # noqa: BLE001 - 捨てるが必ず数える
                bad.append(f"{path.parent.name}/{path.name}:{i}")
                continue
            if isinstance(obj, dict) and isinstance(obj.get("t"), str) and len(obj["t"]) >= 10:
                out.append(obj)
            else:
                bad.append(f"{path.parent.name}/{path.name}:{i}")
    return out


# ---------------------------------------------------------------- 区間の計算

Interval = tuple[float, float]


def merge(ivs: list[Interval]) -> list[Interval]:
    out: list[Interval] = []
    for s, e in sorted(ivs):
        if out and s <= out[-1][1]:
            if e > out[-1][1]:
                out[-1] = (out[-1][0], e)
        else:
            out.append((s, e))
    return out


def intersect(a: list[Interval], b: list[Interval]) -> list[Interval]:
    """どちらも merge 済みであること。"""
    out, i, j = [], 0, 0
    while i < len(a) and j < len(b):
        s, e = max(a[i][0], b[j][0]), min(a[i][1], b[j][1])
        if s < e:
            out.append((s, e))
        if a[i][1] < b[j][1]:
            i += 1
        else:
            j += 1
    return out


def total(ivs: list[Interval], lo: float, hi: float) -> float:
    return sum(max(0.0, min(e, hi) - max(s, lo)) for s, e in ivs)


def frames_to_on(ts: list[float], frame_sec: float) -> list[Interval]:
    return merge([(t, t + frame_sec) for t in ts]) if ts else []


def join_close(ivs: list[Interval], gap: float) -> list[Interval]:
    """間が gap 以下の区間をつなぐ（撮影の取りこぼし 1〜2 枚で画面OFFにしない）。"""
    return [(s, e - gap) for s, e in merge([(s, e + gap) for s, e in ivs])]


def active(events: list[float], idle: float, on: list[Interval]) -> list[Interval]:
    """操作から idle 秒までを使用中とし、画面ONの区間で切る。"""
    return intersect(merge([(t, t + idle) for t in events]), on)


# ---------------------------------------------------------------- 機器ごとの操作の層


@dataclass
class Device:
    name: str
    events: list[float] = field(default_factory=list)  # 操作した時刻（昇順）
    detail: dict[float, str] = field(default_factory=dict)  # 時刻 → 何の操作か（警告用）
    on: list[Interval] = field(default_factory=list)  # 画面が点いて撮影できていた区間
    days: set[str] = field(default_factory=set)  # 記録のある日
    first: float = 0.0
    last: float = 0.0
    dropped: Counter = field(default_factory=Counter)  # 操作から外した理由ごとの件数
    dropped_list: list[tuple[float, str]] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    bad: list[str] = field(default_factory=list)


def default_android_srcs() -> list[Path]:
    srcs = [ANALYSIS / "android-device"]
    srcs += sorted(ANALYSIS.glob("android-backup-*/ContextCap"))
    return [p for p in srcs if p.is_dir()]


def load_android(srcs: list[Path]) -> Device:
    """複数の回収先を (日, 時刻) で重ねる。同じ日が別の回収先にあれば行の和をとる。"""
    dev = Device("スマホ")
    apps: dict[tuple[str, str], str] = {}
    shots: set[tuple[str, str]] = set()
    for src in srcs:
        for d in sorted(p for p in src.iterdir() if p.is_dir() and len(p.name) == 10):
            day = d.name
            for o in read_jsonl(d / "apps.jsonl", dev.bad):
                apps[(day, o["t"])] = o.get("pkg") or "?"
            for o in read_jsonl(d / "ocr.jsonl", dev.bad):
                shots.add((day, o["t"]))
    if not shots:
        return dev
    shot_ts = sorted(stem_to_ts(d, t) for d, t in shots)
    dev.on = join_close(frames_to_on(shot_ts, ANDROID_FRAME_SEC), JOIN_SEC)
    dev.days = {d for d, _ in shots}
    dev.first, dev.last = shot_ts[0], shot_ts[-1]

    seq = sorted((stem_to_ts(d, t), pkg) for (d, t), pkg in apps.items())
    alarm_at: float | None = None
    for t, pkg in seq:
        if pkg in ALARM_PKGS:
            dev.dropped["時計アプリ（目覚まし）"] += 1
            dev.dropped_list.append((t, "時計アプリ"))
            alarm_at = t
            continue
        if alarm_at is not None:
            if t - alarm_at <= ALARM_RETURN_SEC:
                # 鳴り終わり（約10分で自動停止）か、止めた操作で元の画面に戻った行。起きた合図にしない
                dev.dropped["時計アプリの直後の戻り"] += 1
                dev.dropped_list.append((t, f"時計の直後 {pkg}"))
                alarm_at = None
                continue
            # 時計の後、何時間も経ってからの切り替えは起きた後の操作そのもの
            dev.dropped["時計アプリの後だが15分を過ぎたので数えた行"] += 1
            alarm_at = None
        if pkg in OVERLAY_PKGS:
            dev.dropped["systemui（修正前の記録）"] += 1
            continue
        dev.events.append(t)
        dev.detail[t] = pkg
    dev.notes.append("操作 = 前面アプリの切り替え（apps.jsonl）。アプリの中のスクロールは数えられない")
    dev.notes.append("画面ON = 撮影できた時刻（ocr.jsonl）。黒画面（DRM・AOD）の区間は含めない")
    return dev


def load_mac(db: Path, root: Path, signal: str) -> Device:
    dev = Device("PC")
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    rows = con.execute("SELECT day, ts FROM frames ORDER BY ts").fetchall()
    con.close()
    if not rows:
        return dev
    frame_ts = [ts for _, ts in rows]
    dev.on = join_close(frames_to_on(frame_ts, MAC_FRAME_SEC), JOIN_SEC)
    dev.days = {d for d, _ in rows}
    dev.first, dev.last = frame_ts[0], frame_ts[-1]

    keys_by_day: dict[str, list[float]] = {}
    if root.is_dir():
        for d in sorted(p for p in root.iterdir() if p.is_dir() and len(p.name) == 10):
            f = d / "keys.jsonl"
            if f.is_file():
                keys_by_day[d.name] = [stem_to_ts(d.name, o["t"]) for o in read_jsonl(f, dev.bad)]

    frames_by_day: dict[str, list[float]] = defaultdict(list)
    for d, ts in rows:
        frames_by_day[d].append(ts)
    used: Counter = Counter()
    for day in sorted(dev.days | set(keys_by_day)):
        use_keys = signal == "keys" or (signal == "auto" and day in keys_by_day)
        if use_keys:
            ev = keys_by_day.get(day, [])
            used["キー入力"] += 1
            for t in ev:
                dev.detail[t] = "key"
        else:
            ev = frames_by_day.get(day, [])
            used["撮影時刻"] += 1
            for t in ev:
                dev.detail[t] = "frame"
        dev.events.extend(ev)
    dev.events.sort()
    dev.notes.append(
        "操作 = " + " / ".join(f"{k} {v}日" for k, v in used.items())
        + f"（--mac-signal {signal}）。マウスだけの操作は数えられない"
    )
    dev.notes.append("画面ON = 撮影できた時刻（ocr.sqlite frames）。最後の入力の後、画面が消えるまで続く")
    return dev


# ---------------------------------------------------------------- 睡眠


@dataclass
class Sleep:
    start: float  # 最後の操作
    end: float  # 次の操作
    flags: list[str] = field(default_factory=list)
    both: bool = True  # 空白にかかる日すべてで両方の機器の記録がある
    phone_on: float = 0.0  # 空白の中でスマホの画面が点いていた秒数（自動再生・放置ゲーム・寝落ち）
    notes: list[str] = field(default_factory=list)  # 印を付けない補足


def clusters(events: list[float], idle: float) -> list[list[float]]:
    out: list[list[float]] = []
    for t in events:
        if out and t - out[-1][-1] <= idle:
            out[-1].append(t)
        else:
            out.append([t])
    return out


def find_gaps(events: list[float], idle: float, min_gap: float,
              count_lone: bool = False) -> tuple[list[Sleep], list[float]]:
    """操作のかたまりの間で min_gap 以上の空白を全部返す。

    操作が 1 回だけのかたまり（夜中に時刻を見た、など）は空白を割らない。外したものは返す。
    2026-08-14〜10-21 の 63 夜のうち 32 夜で就寝か起床が動く規則なので、count_lone で外せる。
    """
    cs = clusters(events, idle)
    kept = cs if count_lone else [c for c in cs if len(c) >= 2]
    lone = [c[0] for c in cs if len(c) == 1]
    gaps = []
    for a, b in zip(kept, kept[1:]):
        if b[0] - a[-1] >= min_gap:
            gaps.append(Sleep(a[-1], b[0]))
    return gaps, lone


def day_of(t: float) -> str:
    return datetime.fromtimestamp(t).strftime("%Y-%m-%d")


def days_between(s: float, e: float) -> list[str]:
    d = datetime.fromtimestamp(s).date()
    last = datetime.fromtimestamp(e).date()
    out = []
    while d <= last:
        out.append(d.isoformat())
        d += timedelta(days=1)
    return out


# ---------------------------------------------------------------- 表示


def hm(sec: float) -> str:
    m = int(round(sec / 60))
    return f"{m // 60}:{m % 60:02d}"


def clock(t: float, base_day: str) -> str:
    dt = datetime.fromtimestamp(t)
    s = dt.strftime("%H:%M")
    diff = (dt.date() - datetime.strptime(base_day, "%Y-%m-%d").date()).days
    return ("前日" if diff == -1 else f"{diff:+d}日" if diff else "") + s


def width(s: str) -> int:
    return sum(2 if ord(c) > 0x2E80 else 1 for c in s)


def pad(s: str, w: int, right: bool = False) -> str:
    sp = " " * max(0, w - width(s))
    return sp + s if right else s + sp


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--android", type=Path, action="append",
                    help="日付ディレクトリを並べたフォルダ。複数可。既定は android-device と android-backup-*/ContextCap")
    ap.add_argument("--mac-db", type=Path, default=ANALYSIS / "ocr.sqlite")
    ap.add_argument("--mac-root", type=Path, default=MAC_ROOT, help="keys.jsonl のある撮影フォルダ")
    ap.add_argument("--mac-signal", choices=["auto", "keys", "frames"], default="auto",
                    help="PC の操作とみなすもの。auto = keys.jsonl のある日はキー、無い日は撮影時刻")
    ap.add_argument("--idle", type=float, default=300,
                    help="最後の操作から何秒までを使用中とみなすか（既定 300 は仮置き）")
    ap.add_argument("--min-sleep", type=float, default=3.0,
                    help="これより短い空白を睡眠にしたら印を付ける（時間。既定 3 は仮置き）")
    ap.add_argument("--count-lone", action="store_true",
                    help="--idle 秒の中に 1 回しかない操作も、睡眠の空白を区切る操作に数える")
    ap.add_argument("--max-sleep", type=float, default=16.0,
                    help="これより長い空白は記録漏れ・外出を疑って警告する（時間）")
    ap.add_argument("--long-idle", type=float, default=60,
                    help="画面ONのまま操作がない区間を警告に出す長さ（分）")
    ap.add_argument("--since", help="YYYY-MM-DD")
    ap.add_argument("--until", help="YYYY-MM-DD")
    ap.add_argument("--warnings", default="20", help="種類ごとに出す警告の件数。all で全部")
    args = ap.parse_args()

    srcs = args.android or default_android_srcs()
    phone = load_android(srcs)
    pc = load_mac(args.mac_db, args.mac_root, args.mac_signal)
    devices = [phone, pc]
    idle = args.idle

    act = {d.name: active(d.events, idle, d.on) for d in devices}
    union_act = merge(act[phone.name] + act[pc.name])
    union_on = merge(phone.on + pc.on)

    # 睡眠: 両機器の操作を 1 本に並べる。撮影時刻で代用した PC の日は使わない
    # （キー記録の前は画面ロックをかけずに夜通し撮れていた日がある。2026-09-02 は 0〜11 時に毎時 720 枚）
    all_events = sorted(phone.events + [t for t in pc.events if pc.detail[t] != "frame"])
    gaps, lone = find_gaps(all_events, idle, GAP_FLOOR_H * 3600, args.count_lone)
    pc_proxy_days = {day_of(t) for t in pc.events if pc.detail[t] == "frame"}
    for g in gaps:
        missing = Counter()
        for day in days_between(g.start, g.end):
            have = [d.name for d in devices if day in d.days]
            if not have:
                missing["両方"] += 1
            elif len(have) == 1:
                missing[f"{have[0]}のみ"] += 1
        if missing["両方"]:
            g.flags.append("判定不能: 両方の機器の記録が無い日を含む")
        elif missing:
            g.flags.append("片方の機器の記録しかない日を含む（" + "・".join(missing) + "）")
        if g.end - g.start > args.max_sleep * 3600:
            g.flags.append(f"{args.max_sleep:g}時間を超える（記録漏れ・外出？）")
        # スマホは表の列に出す。PC は最後の入力の後も画面が消えるまで撮れ続けるので、長いときだけ警告
        g.phone_on = total(phone.on, g.start, g.end)
        pc_on = total(pc.on, g.start, g.end)
        if pc_on >= ON_IN_GAP_MIN * 60:
            if any(day in pc_proxy_days for day in days_between(g.start, g.end)):
                # キー記録の前の日は PC の操作が分からない。PC を使っていたなら就寝・起床がずれる
                g.flags.append(f"空白の中で PC の撮影が {hm(pc_on)}（キー記録の前の日で、操作か分からない）")
            else:
                g.notes.append(f"空白の中で PC の画面ONが {hm(pc_on)}")
        lone_in = [t for t in lone if g.start < t < g.end]
        if lone_in:
            g.notes.append("単発の操作を無視: " + ", ".join(
                datetime.fromtimestamp(t).strftime("%H:%M") for t in lone_in[:5])
                + (f" ほか{len(lone_in) - 5}件" if len(lone_in) > 5 else ""))
        if datetime.fromtimestamp(g.end).hour >= NIGHT_END_H:
            g.flags.append(f"起床が{NIGHT_END_H}時以降（昼の空白？）")
        if g.end - g.start < args.min_sleep * 3600:
            g.flags.append(f"{args.min_sleep:g}時間未満（分割睡眠か、夜中に何度も操作した）")
        g.both = not missing

    by_day: dict[str, list[Sleep]] = defaultdict(list)
    for g in gaps:
        by_day[day_of(g.end)].append(g)

    all_days = sorted(phone.days | pc.days)
    if args.since:
        all_days = [d for d in all_days if d >= args.since]
    if args.until:
        all_days = [d for d in all_days if d <= args.until]
    if not all_days:
        print("対象の日が無い", file=sys.stderr)
        return 1

    warn: dict[str, list[str]] = defaultdict(list)
    header = ["日付", "就寝", "起床", "睡眠", "(画面ON)", "スマホ操作", "(画面ON)", "PC操作", "(画面ON)", "合成操作", "(画面ON)"]
    table: list[list[str]] = []
    sums: list[list[str]] = []
    for day in all_days:
        lo = datetime.strptime(day, "%Y-%m-%d").timestamp()
        hi = lo + 86400
        row = [day]
        # その日に終わる空白のうち一番長いもの。昼(NIGHT_END_H 時以降)に終わる空白は夜の空白が無い時だけ
        cand = sorted(by_day.get(day, []),
                      key=lambda g: (datetime.fromtimestamp(g.end).hour < NIGHT_END_H, g.end - g.start),
                      reverse=True)
        if cand:
            g = cand[0]
            span = f"{day} {clock(g.start, day)}→{clock(g.end, day)}（{hm(g.end - g.start)}）"
            if any(f.startswith("判定不能") for f in g.flags) or g.end - g.start > args.max_sleep * 3600:
                row += ["不明", "不明", "", ""]
            elif not g.both:
                row += ["片方のみ", "", "", ""]
            else:
                mark = "*" if g.flags else ""
                row += [clock(g.start, day), clock(g.end, day) + mark, hm(g.end - g.start), hm(g.phone_on)]
            for f in g.flags + g.notes:
                warn["睡眠"].append(f"{span}: {f}")
            for o in cand[1:]:
                if o.end - o.start >= args.min_sleep * 3600:
                    warn["睡眠"].append(
                        f"{span}: 同じ日に終わる別の空白 {clock(o.start, day)}→{clock(o.end, day)}（{hm(o.end - o.start)}）")
        else:
            row += ["—", "—", "", ""]
            warn["睡眠"].append(f"{day} {GAP_FLOOR_H:g}時間以上の空白がこの日に終わっていない")
        for d in devices:
            if day in d.days:
                partial = "~" if day_of(d.first) == day or day_of(d.last) == day else ""
                proxy = "†" if d is pc and day in pc_proxy_days else ""
                row += [hm(total(act[d.name], lo, hi)) + partial + proxy, hm(total(d.on, lo, hi)) + partial]
            else:
                row += ["記録なし", ""]
        if all(day in d.days for d in devices):
            row += [hm(total(union_act, lo, hi)), hm(total(union_on, lo, hi))]
        else:
            row += ["—", ""]
        table.append(row)
        sums.append(row)

    # 画面ONのまま操作がない長い区間（自動再生・放置・撮影の止め忘れ）
    long_idle = args.long_idle * 60
    for d in devices:
        ev = d.events
        for s, e in d.on:
            if e - s < long_idle:
                continue
            i = bisect.bisect_left(ev, s)
            pts = [s] + ev[i:bisect.bisect_right(ev, e)] + [e]
            for a, b in zip(pts, pts[1:]):
                if b - a >= long_idle:
                    what = d.detail.get(a, "画面ONの始まり") if a != s else "画面ONの始まり"
                    if a == s and d.name == phone.name:
                        j = bisect.bisect_right(ev, a) - 1
                        what = f"直前の前面 {d.detail.get(ev[j], '?')}" if j >= 0 else "前面不明"
                    warn[f"{d.name}: 画面ONのまま操作が{args.long_idle:g}分以上ない"].append(
                        (b - a, f"{datetime.fromtimestamp(a).strftime('%Y-%m-%d %H:%M')} から {hm(b - a)}  {what}"))

    for d in devices:
        for k, v in d.dropped.items():
            warn[f"{d.name}: 操作から外した行"].append(f"{k}: {v}件")
        if d.bad:
            bad = sorted(set(d.bad))  # 同じ日が複数の回収先にあると同じ行を 2 回数える
            warn[f"{d.name}: 読めなかった行"].append(f"{len(bad)}件（例: {', '.join(bad[:3])}）")
    alarm_days = Counter(day_of(t) for t, k in phone.dropped_list if k == "時計アプリ")
    if alarm_days:
        warn["スマホ: 操作から外した行"].append(
            "時計アプリが前に出た日: " + ", ".join(f"{d[5:]}×{n}" for d, n in sorted(alarm_days.items())))

    # ---- 出力
    print(f"使用中とみなす長さ: 最後の操作から {idle:g} 秒（--idle。仮置き。本人が決めた値ではない）")
    print(f"睡眠 = 両機器の操作を1本に並べ、その日に終わる一番長い空白。{args.min_sleep:g} 時間未満なら * を付ける（--min-sleep。仮置き）")
    print("      " + ("単発の操作も区切りに数える（--count-lone）" if args.count_lone
                      else f"{idle:g} 秒の中に 1 回しかない操作は区切りに数えない（仮置き。--count-lone で数える）"))
    for d in devices:
        if d.events:
            print(f"{d.name}: {datetime.fromtimestamp(d.first):%Y-%m-%d %H:%M} 〜 {datetime.fromtimestamp(d.last):%Y-%m-%d %H:%M}"
                  f"  記録のある日 {len(d.days)}  操作 {len(d.events)}件")
        else:
            print(f"{d.name}: 記録なし")
        for n in d.notes:
            print(f"  - {n}")
    print()
    # 平均: 両方の機器が 1 日分そろっている日だけ（~ と 記録なし を除く）
    full = [r for r in sums if not any("~" in c or c == "記録なし" for c in r[5:])]
    if full:
        avg = [f"平均({len(full)}日)", "", "", "", ""]
        for i in range(5, len(header)):
            vals = [int(c.rstrip("~†").split(":")[0]) * 60 + int(c.rstrip("~†").split(":")[1])
                    for c in (r[i] for r in full) if ":" in c]
            avg.append(hm(sum(vals) / len(vals) * 60) if vals else "")
        table.append(avg)
    widths = [max(width(r[i]) for r in [header] + table) for i in range(len(header))]
    print("  ".join(pad(h, widths[i], i > 0) for i, h in enumerate(header)))
    for r in table:
        print("  ".join(pad(c, widths[i], i > 0) for i, c in enumerate(r)))
    print()
    print("就寝 = その日に終わった空白の始まり（前日 = 前の日の夜）。起床 = 空白の後の最初の操作")
    print("片方のみ = 空白にかかる日に、片方の機器の記録しかない（値は警告に出す）")
    print("睡眠の (画面ON) = その空白の中でスマホの画面が点いていた時間。操作は無いが、見ていたのか寝ていたのかは区別できない")
    print("* = 下の警告に当てはまる。~ = 記録の最初か最後の日（1日分そろっていない）")
    print("† = キー記録（keys.jsonl）の前の日。PC の操作を撮影時刻で代用（画面ONと同じ値）。睡眠の判定には使っていない")
    print("操作 = 操作から --idle 秒までを画面ONの区間で切って足したもの。(画面ON) は上限")
    print("合成 = スマホと PC の和集合（同時に使っていた時間は 1 回）。どちらかの記録が無い日は出さない")

    limit = None if args.warnings == "all" else int(args.warnings)
    print("\n== 警告 ==")
    for k, items in warn.items():
        if items and isinstance(items[0], tuple):
            items = [s for _, s in sorted(items, reverse=True)]
        print(f"[{k}] {len(items)}件")
        for s in items[:limit]:
            print(f"  {s}")
        if limit is not None and len(items) > limit:
            print(f"  ほか {len(items) - limit} 件（--warnings all で全部）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
