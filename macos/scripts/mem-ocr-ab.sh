#!/usr/bin/env bash
# OCRIndexer の backlog 消化のメモリを、2 つの版のソースで同時に測る（mem-ocr-bench.swift）。
#
#   macos/scripts/mem-ocr-ab.sh <A のソースのディレクトリ> <B のソースのディレクトリ> [枚数=60] [組=5]
#
# ソースのディレクトリには OCRIndexer / OCRStore / OCRLayout / OCRFailureStreak / CaptureFile の .swift を置く。
# 変更前は `git show <base>:macos/Sources/ContextCap/<名前>.swift` で取り出す。
# 入力は ~/ContextCap の最新の日から等間隔に選んだ jpg を `cp -c` で写したもの（PII なので最後に消す）。
# A と B は同時に走らせる（機械の負荷がそろう）。DB はそれぞれ新しく作る。
# 出力: 本体の checkout の artifacts/mem-ocr-ab/<時刻>/runs.csv
set -euo pipefail
A=$1; B=$2; N=${3:-60}; PAIRS=${4:-5}
HERE=$(cd "$(dirname "$0")" && pwd)
MAIN_CHECKOUT=$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")
OUT="$MAIN_CHECKOUT/artifacts/mem-ocr-ab/$(date +%Y%m%d-%H%M%S)"
WORK=$(mktemp -d /tmp/mem-ocr-ab.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT"

for side in A B; do
  src=$([ "$side" = A ] && echo "$A" || echo "$B")
  swiftc -O -parse-as-library "$src"/{OCRIndexer,OCRStore,OCRLayout,OCRFailureStreak,CaptureFile}.swift \
    "$HERE/mem-ocr-bench.swift" -o "$WORK/bench-$side" 2>&1 | grep -E 'error' && exit 1 || true
done

day=$(ls "$HOME/ContextCap" | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' | sort | while read -r d; do
  [ -n "$(find "$HOME/ContextCap/$d" -maxdepth 1 -name '*.jpg' -print -quit)" ] && echo "$d"; done | tail -1)
mkdir -p "$WORK/root/$day"
total=$(find "$HOME/ContextCap/$day" -maxdepth 1 -name '*.jpg' | wc -l | tr -d ' ')
step=$(( total / N > 0 ? total / N : 1 ))
find "$HOME/ContextCap/$day" -maxdepth 1 -name '*.jpg' | sort | awk -v s="$step" 'NR % s == 0' | head -n "$N" \
  | tr '\n' '\0' | xargs -0 -J % cp -c % "$WORK/root/$day/"
echo "input: $(ls "$WORK/root/$day" | wc -l | tr -d ' ') 枚（${day}）" | tee "$OUT/input.txt"

echo "pair,side,peak_mb,end_mb,frames,failed,secs" > "$OUT/runs.csv"
for i in $(seq 1 "$PAIRS"); do
  echo "== pair $i / $PAIRS  $(date +%T)  load: $(uptime | sed 's/.*averages: //')"
  for side in A B; do rm -rf "$WORK/w-$side"; mkdir "$WORK/w-$side"; done
  "$WORK/bench-A" "$WORK/root" "$WORK/w-A" > "$OUT/pair$i-A.txt" & wa=$!
  "$WORK/bench-B" "$WORK/root" "$WORK/w-B" > "$OUT/pair$i-B.txt" & wb=$!
  wait $wa $wb
  for side in A B; do
    tail -1 "$OUT/pair$i-$side.txt" | sed -E 's/peak_mb=([^ ]+) end_mb=([^ ]+) frames=([^ ]+) failed=([^ ]+) secs=([^ ]+)/\1,\2,\3,\4,\5/' \
      | sed "s/^/$i,$side,/" >> "$OUT/runs.csv"
  done
  tail -2 "$OUT/runs.csv"
done
echo "runs: $OUT/runs.csv"
