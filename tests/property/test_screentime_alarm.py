"""過去の不具合: 時計アプリの後の切り替えを、何時間後でも捨てていた（0154f1f、PR #27）。

screentime.py は、目覚ましで前に出た時計アプリの行と、その直後の 1 行（鳴り終わりや止めた操作で
元の画面に戻った行）を操作に数えない。直す前は直後の 1 行を時間に関係なく捨てたので、
時計の数時間後に起きて最初に開いたアプリが操作から消え、起床の時刻がずれた。
自動停止は鳴ってから約 10 分なので、捨てるのは 15 分以内だけにした。

性質: 任意のアプリ切り替えの列で、load_android が操作に数える時刻は、次の素直なモデルと一致する。
- 時計アプリの行は数えない
- 時計アプリの行の直後の 1 行は、15 分以内なら数えない。15 分を過ぎていれば数える
- com.android.systemui の行は数えない
実データは使わない（一時ディレクトリに合成の apps.jsonl と ocr.jsonl を作る）。
"""

import json
from datetime import datetime, timedelta
from pathlib import Path

from conftest import load_script
from hypothesis import given, settings
from hypothesis import strategies as st

st_mod = load_script("screentime")

ALARM = "com.google.android.deskclock"
PKGS = [ALARM, "com.android.deskclock", "com.android.systemui", "com.example.chat",
        "com.example.browser", "com.google.android.apps.nexuslauncher"]
BASE = datetime(2026, 11, 20, 0, 0, 0)

# 前の行からの間隔（秒）。15 分の前後を濃く引く
gap_st = st.one_of(
    st.integers(min_value=1, max_value=120),
    st.integers(min_value=880, max_value=920),
    st.integers(min_value=900 - 2, max_value=900 + 2),
    st.integers(min_value=1000, max_value=6 * 3600),
)
rows_st = st.lists(st.tuples(gap_st, st.sampled_from(PKGS)), min_size=1, max_size=40)


def write_device(root: Path, rows: list[tuple[int, str]]) -> list[tuple[float, str]]:
    """行を日付ディレクトリに書き、(epoch, pkg) を返す。ocr.jsonl は最初の行に 1 枚だけ置く。"""
    t = BASE
    out = []
    for gap, pkg in rows:
        t += timedelta(seconds=gap, milliseconds=(gap * 7) % 1000)
        day = root / t.strftime("%Y-%m-%d")
        day.mkdir(parents=True, exist_ok=True)
        stem = t.strftime("%H%M%S_") + f"{t.microsecond // 1000:03d}"
        with (day / "apps.jsonl").open("a") as fh:
            fh.write(json.dumps({"t": stem, "pkg": pkg}) + "\n")
        if not out:
            with (day / "ocr.jsonl").open("a") as fh:
                fh.write(json.dumps({"t": stem, "status": "ok", "text": ""}) + "\n")
        out.append((st_mod.stem_to_ts(day.name, stem), pkg))
    return out


def model(seq: list[tuple[float, str]]) -> list[float]:
    events = []
    alarm_at = None
    for t, pkg in seq:
        if pkg in st_mod.ALARM_PKGS:
            alarm_at = t
            continue
        if alarm_at is not None:
            near = t - alarm_at <= 15 * 60
            alarm_at = None
            if near:
                continue
        if pkg in st_mod.OVERLAY_PKGS:
            continue
        events.append(t)
    return events


@settings(max_examples=300, deadline=None)
@given(rows=rows_st)
def test_rows_after_the_clock_are_dropped_only_within_15_minutes(tmp_path_factory, rows):
    root = tmp_path_factory.mktemp("android")
    seq = write_device(root, rows)
    dev = st_mod.load_android([root])
    assert dev.events == model(seq)
