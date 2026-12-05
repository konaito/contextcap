#!/bin/sh
# 端末で動いている ContextCap（Android、CaptureService のプロセス）のメモリを一定間隔で CSV に残す。読むだけ。
#
#   scripts/mem-sample-android.sh <秒数> <間隔秒> <出力.csv>
#
# 列: 経過秒, TOTAL PSS(KB), Native Heap PSS(KB), Java Heap PSS(KB), Graphics PSS(KB), 充電中か
# 値は `adb shell dumpsys meminfo app.imichat.contextcap` の App Summary。
# Graphics は撮影の HardwareBuffer、Native Heap は ML Kit（OCR は充電中にだけ回る）が主に効く。
# 充電の有無で OCR が回るかが変わるので、比べるときは同じ電源状態の行だけを比べる。
set -eu
duration=$1; interval=$2; out=$3
PKG=app.imichat.contextcap

# USB と Tailscale の両方でつないでいるときは ANDROID_SERIAL で 1 台を選ぶ（adb が読む）
if [ -z "${ANDROID_SERIAL:-}" ]; then
  n=$(adb devices | awk 'NR>1 && $2=="device"' | wc -l | tr -d ' ')
  [ "$n" = "1" ] || { echo "adb の端末が 1 台ではない（${n} 台）。ANDROID_SERIAL で選ぶ" >&2; exit 2; }
fi

echo "t,total_pss_kb,native_pss_kb,java_pss_kb,graphics_pss_kb,plugged" > "$out"
start=$(date +%s)
while :; do
  now=$(date +%s); t=$((now - start))
  [ "$t" -gt "$duration" ] && break
  m=$(adb shell dumpsys meminfo "$PKG" | tr -d '\r')
  pick() { printf '%s\n' "$m" | awk -v k="$1" '$0 ~ "^ *"k":" { sub(/^ *[^:]*: */, ""); print $1; exit }'; }
  total=$(printf '%s\n' "$m" | awk '/TOTAL PSS:/ { print $3; exit }')
  plugged=$(adb shell dumpsys battery | tr -d '\r' | awk '/powered: true/ { p=1 } END { print p ? 1 : 0 }')
  echo "$t,${total:-},$(pick 'Native Heap'),$(pick 'Java Heap'),$(pick 'Graphics'),$plugged" >> "$out"
  sleep "$interval"
done
