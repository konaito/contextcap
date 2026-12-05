#!/usr/bin/env bash
# Android 版の 2 つの APK を端末に交互に入れ、同じ手順で dumpsys meminfo の PSS を比べる。
#
#   ANDROID_SERIAL=<serial> scripts/mem-ab-android.sh <A.apk> <B.apk> [組=5] [電源なしで測る秒=90] [元に戻す.apk]
#
# 1 回 = adb install -r → 撮影の再開を待つ → 充電中のまま 60 秒（OCR が回り ML Kit が作られる）を 10 秒ごとに測る
#        → `dumpsys battery unplug` で電源なしに見せ、20 秒置いて <秒> の間 10 秒ごとに測る → `dumpsys battery reset`。
# A, B, A, B … の順に入れる。最後に 5 番目の引数の APK（端末に元から入っていた版）を入れ直し、撮影が続くことを確かめる。
# 端末の撮影データは消さない（install -r は上書き。uninstall はしない）。読むのはファイル名と ocr.jsonl の行数だけ。
# 出力: 本体の checkout の artifacts/mem-ab-android/<時刻>/samples.csv と runs.csv
set -euo pipefail
A=$1; B=$2; PAIRS=${3:-5}; SECS=${4:-90}; RESTORE=${5:-}
PKG=app.imichat.contextcap
ROOT_ON_DEVICE=/storage/emulated/0/Android/data/$PKG/files/ContextCap
REPO=$(cd "$(dirname "$0")/.." && pwd)
MAIN_CHECKOUT=$(dirname "$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)")
OUT="$MAIN_CHECKOUT/artifacts/mem-ab-android/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
[ -n "${ANDROID_SERIAL:-}" ] || { echo "ANDROID_SERIAL を指定する" >&2; exit 2; }
# 途中で止まっても電源の見せかけは戻す
trap 'adb shell dumpsys battery reset >/dev/null 2>&1 || true' EXIT

sh_() { adb shell "$@" | tr -d '\r'; }
today() { date +%Y-%m-%d; }
latest_jpg() { sh_ "ls $ROOT_ON_DEVICE/$(today) 2>/dev/null" | grep '\.jpg$' | sort | tail -1; }
ocr_lines() { sh_ "cat $ROOT_ON_DEVICE/$(today)/ocr.jsonl 2>/dev/null | wc -l" | tr -d ' '; }
# failed の行も行数には入るので別に数える（Android は failed を読み直さない）
ocr_failed() { sh_ "grep -c '\"status\":\"failed\"' $ROOT_ON_DEVICE/$(today)/ocr.jsonl 2>/dev/null || true" | tr -d ' '; }

sample() {  # run, side, phase
  local m total native java gfx
  m=$(adb shell dumpsys meminfo "$PKG" | tr -d '\r')
  total=$(printf '%s\n' "$m" | awk '/TOTAL PSS:/ && !f { print $3; f=1 }')
  native=$(printf '%s\n' "$m" | awk '/^ *Native Heap:/ && !f { print $3; f=1 }')
  java=$(printf '%s\n' "$m" | awk '/^ *Java Heap:/ && !f { print $3; f=1 }')
  gfx=$(printf '%s\n' "$m" | awk '/^ *Graphics:/ && !f { print $2; f=1 }')
  # 画面が点いているか（Awake の行だけを比べる）と、電源が本当につながっているか（本人が抜くことがある）
  wake=$(sh_ 'dumpsys power' | awk -F= '/mWakefulness=/ && !f {print $2; f=1}')
  ac=$(sh_ 'dumpsys battery' | awk '/powered: true/ {p=1} END {print p ? 1 : 0}')
  echo "$1,$2,$3,$(date +%s),${total:-},${native:-},${java:-},${gfx:-},${wake},${ac}" >> "$OUT/samples.csv"
}

install_and_wait() {
  adb install -r "$1" > /dev/null
  local before; before=$(latest_jpg)
  for _ in $(seq 1 30); do
    sleep 2
    [ -n "$(sh_ "pidof $PKG")" ] && [ "$(latest_jpg)" != "$before" ] && return 0
  done
  echo "WARN: 60 秒待っても新しい jpg が無い（画面が消えている？）" >&2
}

echo "run,side,phase,epoch,total_pss_kb,native_pss_kb,java_pss_kb,graphics_pss_kb,wakefulness,powered" > "$OUT/samples.csv"
echo "run,side,apk_sha,ocr_lines_before,ocr_lines_after,ocr_failed_after,jpg_after,wakefulness" > "$OUT/runs.csv"
run=0
for i in $(seq 1 "$PAIRS"); do
  for side in A B; do
    run=$((run + 1)); apk=$([ "$side" = A ] && echo "$A" || echo "$B")
    echo "== run $run ($side) $(date +%T)"
    install_and_wait "$apk"
    o0=$(ocr_lines)
    for _ in 1 2 3 4 5 6; do sleep 10; sample "$run" "$side" plugged; done
    adb shell dumpsys battery unplug
    sleep 20
    end=$(( $(date +%s) + SECS ))
    while [ "$(date +%s)" -lt "$end" ]; do sample "$run" "$side" unplugged; sleep 10; done
    adb shell dumpsys battery reset
    echo "$run,$side,$(shasum -a 256 "$apk" | cut -c1-12),$o0,$(ocr_lines),$(ocr_failed),$(latest_jpg),$(sh_ 'dumpsys power' | awk -F= '/mWakefulness=/ && !f {print $2; f=1}')" >> "$OUT/runs.csv"
    tail -1 "$OUT/runs.csv"
  done
done

if [ -n "$RESTORE" ]; then
  echo "== restore $(date +%T)"
  install_and_wait "$RESTORE"
  echo "restored $(shasum -a 256 "$RESTORE" | cut -c1-12) latest_jpg $(latest_jpg)" | tee "$OUT/restore.txt"
fi

# 側ごと・電源状態ごとの中央値（KB）。画面が点いていた（Awake）行だけ
for phase in plugged unplugged; do
  for side in A B; do
    for col in 5 6 8; do
      awk -F, -v p="$phase" -v s="$side" -v c="$col" 'NR>1 && $2==s && $3==p && $9=="Awake" {print $c}' "$OUT/samples.csv" | sort -n \
        | awk -v p="$phase" -v s="$side" -v c="$col" '{a[NR]=$1} END {if (NR) printf "%s %s %s median %d min %d max %d n %d\n", p, s, (c==5?"total":(c==6?"native":"graphics")), a[int((NR+1)/2)], a[1], a[NR], NR}'
    done
  done
done | tee "$OUT/summary.txt"
echo "out: $OUT"
