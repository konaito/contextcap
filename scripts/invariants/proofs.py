#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["z3-solver==4.15.4.0"]
# ///
"""小さい算術の不変条件を z3 で証明する（反例があれば出す）。

    scripts/invariants/proofs.py

**ここで証明しているのは、コードを手で写したモデルである。** 写し間違いがあればコードについては何も言えない。
同じ性質を実コードの試験でも確かめていて、対応は docs/invariants.md の「確かめ方」の列に書いてある。
各項目は「否定が unsat（= どの入力でも成り立つ）」か、「反例が sat（= 入力を 1 つ出す）」を出力する。
"""

import sys

from z3 import (
    And, BitVec, BitVecVal, Bool, BoolVal, Concat, Extract, If, Implies, Int, Not, Or, Solver,
    UGE, ULE, ZeroExt, BVMulNoOverflow, sat, unsat,
)

results = []


def prove(name: str, claim) -> None:
    s = Solver()
    s.add(Not(claim))
    r = s.check()
    ok = r == unsat
    results.append(ok)
    print(f"{'証明' if ok else '反例'}  {name}" + ("" if ok else f"\n      {s.model()}"))


def find(name: str, condition) -> None:
    """反例を探す。見つかれば期待どおり（反例あり）として出す"""
    s = Solver()
    s.add(condition)
    r = s.check()
    results.append(r == sat)
    print(f"{'反例' if r == sat else '無し'}  {name}" + (f"\n      {s.model()}" if r == sat else ""))


# R5 Retention.kt: targetBytes = budgetBytes / 10 * LOW_WATERMARK_TENTHS（Long、9）
# 0 以上の数では Kotlin の / は切り捨てなので、整数のモデルで書ける。Long の範囲は前提に入れる
LONG_MAX = 2**63 - 1
b = Int("budget")
target = (b / 10) * 9  # z3 の Int の / は 0 以上の数では切り捨て
prove("R5 0 ≤ budget ≤ Long.MAX なら 0 ≤ budget/10*9 ≤ budget（掛け算も Long を超えない）",
      Implies(And(b >= 0, b <= LONG_MAX), And(target >= 0, target <= b, target <= LONG_MAX)))

# S5 TailnetAddress.isCgnat: b[0] == 100 && (b[1] and 0xc0) == 0x40 ⇔ 100.64.0.0/10
a = BitVec("ipv4", 32)
b0, b1 = Extract(31, 24, a), Extract(23, 16, a)
code = And(b0 == 100, (b1 & 0xC0) == 0x40)
spec = And(UGE(a, BitVecVal(0x64400000, 32)), ULE(a, BitVecVal(0x647FFFFF, 32)))
prove("S5 isCgnat ⇔ 100.64.0.0 ≤ addr ≤ 100.127.255.255", code == spec)

# D7 OCRStore.key: 先頭 8 バイトを Int64 に (acc << 8) | byte で畳む ⇔ big-endian の符号付き 64bit
bs = [BitVec(f"byte{i}", 8) for i in range(8)]
acc = BitVecVal(0, 64)
for x in bs:
    acc = (acc << 8) | ZeroExt(56, x)  # Swift の Int64(UInt8) は 0 拡張。<< は桁あふれを捨てる
prove("D7 key の畳み込み = 8 バイトをそのまま並べた符号付き 64bit（ocr-compact.py と同じ値）",
      acc == Concat(*bs))

# B1 FrameBlackness.luma: (r*299 + g*587 + b*114) / 1000（Int）。0 以上なので切り捨ての整数で書ける
r, g, bl, r2 = Int("r"), Int("g"), Int("b"), Int("r2")
chan = lambda v: And(v >= 0, v <= 255)
raw = r * 299 + g * 587 + bl * 114
luma, luma2 = raw / 1000, (r2 * 299 + g * 587 + bl * 114) / 1000
prove("B1 0 ≤ luma ≤ 255、途中の値は 255,000 以下で Int を超えない",
      Implies(And(chan(r), chan(g), chan(bl)), And(luma >= 0, luma <= 255, raw <= 255_000)))
prove("B2 luma はチャンネルについて単調（r ≤ r2 なら luma ≤ luma2）",
      Implies(And(chan(r), chan(r2), chan(g), chan(bl), r <= r2), luma <= luma2))

# B3 FrameBlackness: pixels.size < width * height（Int の掛け算）
w, h = BitVec("w", 32), BitVec("h", 32)
find("B3 w > 0, h > 0 なのに w*h ≤ 0（Int の桁あふれで大きさの検査をすり抜ける）",
     And(w > 0, h > 0, w * h <= 0))
prove("B3' 呼び出し側の大きさ（1〜160px）では桁あふれしない",
      Implies(And(w >= 1, w <= 160, h >= 1, h <= 160), And(w * h > 0, BVMulNoOverflow(w, h, True))))

# R6 Retention.sweep の break: 古い順に並べた上で「保持期間外でも上限超過でもない最初の 1 枚」で止めても、
# 全部を最後まで見た場合と消す集合が同じ（n 枚まで、時刻・大きさ・OCR 済みかは任意）
N = 8
times = [Int(f"t{i}") for i in range(N)]
sizes = [Int(f"s{i}") for i in range(N)]
secured = [Bool(f"ok{i}") for i in range(N)]
cutoff, limit, total0 = Int("cutoff"), Int("limit"), Int("total0")
pre = [times[i] <= times[i + 1] for i in range(N - 1)] + [s >= 0 for s in sizes] + [total0 == sum(sizes)]
total_a, total_b, stopped = total0, total0, BoolVal(False)
same = []
for i in range(N):
    cond_a = Or(times[i] < cutoff, total_a > limit)
    del_a = And(Not(stopped), cond_a, secured[i])
    stopped = Or(stopped, Not(cond_a))
    total_a = If(del_a, total_a - sizes[i], total_a)
    del_b = And(Or(times[i] < cutoff, total_b > limit), secured[i])
    total_b = If(del_b, total_b - sizes[i], total_b)
    same.append(del_a == del_b)
prove(f"R6 途中で break しても、最後まで見たときと消す画像が同じ（{N} 枚まで）", Implies(And(*pre), And(*same)))
# 前提の「古い順」を外すと成り立たない（break が並べ替えに依存していることの確認）
s = Solver()
s.add(*[x for x in pre if not str(x).startswith("t")], Not(And(*same)))
print(f"{'反例' if s.check() == sat else '無し'}  R6' 並べ替えを外すと break で消し残す（前提が要ることの確認）")

print(f"\n{sum(results)}/{len(results)} 件が期待どおり")
sys.exit(0 if all(results) else 1)
