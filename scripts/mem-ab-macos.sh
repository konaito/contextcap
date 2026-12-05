#!/usr/bin/env bash
# macOS 版の 2 つのビルドを同時に走らせ、phys_footprint を比べる。
# 本人の常駐アプリには触れない（.claude/skills/verify-contextcap-macos の台本で、一時ルートと DB の複製を使う）。
#
#   (cd macos && SKIP_INSTALL=1 ./scripts/build-app.sh)        # 変更後 → macos/build/ContextCap.app
#   git archive <base> macos assets | tar -x -C /tmp/base && (cd /tmp/base/macos && SKIP_INSTALL=1 ./scripts/build-app.sh)
#   scripts/mem-ab-macos.sh /tmp/base/macos/build/ContextCap.app macos/build/ContextCap.app 5 400
#
# 1 組 = A と B を同時に起動（どちらも --clone: 本物と同じ jpg の木と ocr.sqlite の複製。BACKLOG=N で起動時の backlog）→
#        <秒> の間 5 秒ごとに footprint を取る → 両方止める。同時に走らせるので画面の中身と機械の負荷がそろう。
# 400 秒にするのは、起動直後と 300 秒後の 2 回の Retention（5 分ごと）を含めるため。
# 出力: 本体の checkout の artifacts/mem-ab/<時刻>/runs.csv と、各回の footprint.csv
set -euo pipefail
A=$1; B=$2; PAIRS=${3:-5}; SECS=${4:-400}
REPO=$(cd "$(dirname "$0")/.." && pwd)
S="$REPO/.claude/skills/verify-contextcap-macos/scripts/verify-macos.sh"
MAIN_CHECKOUT=$(dirname "$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)")
OUT="$MAIN_CHECKOUT/artifacts/mem-ab/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
echo "pair,side,app,median_mb,max_mb,peak_mb,frames_before,frames_after,failed_after,evidence" > "$OUT/runs.csv"
trap '"$S" stop memA >/dev/null 2>&1 || true; "$S" stop memB >/dev/null 2>&1 || true' EXIT

for i in $(seq 1 "$PAIRS"); do
  echo "== pair $i / $PAIRS  $(date +%T)  load: $(uptime | sed 's/.*averages: //')"
  "$S" launch memA "$A" --clone
  "$S" launch memB "$B" --clone
  "$S" mem memA "$SECS" 5 > "$OUT/pair$i-A.txt" 2>&1 &
  wa=$!
  "$S" mem memB "$SECS" 5 > "$OUT/pair$i-B.txt" 2>&1 &
  wb=$!
  wait $wa $wb
  for side in A B; do
    f="$OUT/pair$i-$side.txt"
    ev=$(sed -n 's/^evidence: //p' "$f")
    app=$(sed -n 's/^app //p' "$f")
    med=$(awk '/^footprint_mb median/{print $3}' "$f"); max=$(awk '/^footprint_mb median/{print $5}' "$f")
    peak=$(awk '/^peak_mb/{print $2}' "$f")
    rows=$(sed -n 's/^frames(count|failed) //p' "$f")   # "a|b -> c|d"
    fb=$(echo "$rows" | awk '{split($1,x,"|"); print x[1]}'); fa=$(echo "$rows" | awk '{split($3,x,"|"); print x[1]}')
    fail=$(echo "$rows" | awk '{split($3,x,"|"); print x[2]}')
    echo "$i,$side,$app,$med,$max,$peak,$fb,$fa,$fail,$ev" >> "$OUT/runs.csv"
  done
  "$S" stop memA; "$S" stop memB
  tail -2 "$OUT/runs.csv"
done
echo "runs: $OUT/runs.csv"
