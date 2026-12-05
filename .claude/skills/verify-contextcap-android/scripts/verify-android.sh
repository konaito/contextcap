#!/usr/bin/env bash
# ContextCap Android の撮影が動いているかを、adb だけで確かめる台本。
# 端末の撮影データは読むだけ（ファイル名の一覧）。画像・OCR は取り出さない（PII）。
#
#   verify-android.sh doctor                 # 読むだけ。接続・プロセス・a11y の状態・最新の撮影
#   verify-android.sh capture [秒=25]        # 待って、新しい jpg が増えるか
#   verify-android.sh uia-reattach [回数=5]  # uiautomator dump を続けて打ち、落ちずに撮影へ戻るか
#
# 証拠は本体の checkout の artifacts/verify-android/<時刻>-<サブコマンド>/ に残す（gitignore 済み）。
set -euo pipefail

PKG=app.imichat.contextcap
ROOT_ON_DEVICE=/storage/emulated/0/Android/data/$PKG/files/ContextCap

# worktree から走らせても本体の checkout に証拠を置く
common=$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir)
MAIN_CHECKOUT=$(dirname "$common")
RUN_DIR="$MAIN_CHECKOUT/artifacts/verify-android/$(date +%Y%m%d-%H%M%S)-${1:-doctor}"
mkdir -p "$RUN_DIR"
trap 'echo "evidence: $RUN_DIR"' EXIT

sh_() { adb shell "$@" | tr -d '\r'; }
# grep -m1 や head は途中で読むのをやめ、pipefail の下で SIGPIPE(141) になる。最後まで読んで最初の 1 行を返す
first() { awk -v re="$1" '$0 ~ re && !f { sub(/^ +/, ""); print; f=1 }'; }

require_device() {
  local n
  # USB と Tailscale（adb tcpip）の両方でつないでいると 2 台に見える。ANDROID_SERIAL で 1 台を選ぶ（adb が読む）
  if [ -n "${ANDROID_SERIAL:-}" ]; then
    adb devices | awk -v s="$ANDROID_SERIAL" 'NR>1 && $1==s && $2=="device" {f=1} END {exit !f}' && return
    echo "FAIL: ANDROID_SERIAL=${ANDROID_SERIAL} が adb devices に無い" >&2
    exit 2
  fi
  n=$(adb devices | awk 'NR>1 && $2=="device"' | wc -l | tr -d ' ')
  if [ "$n" != "1" ]; then
    echo "FAIL: adb の端末が 1 台ではない（$n 台）。adb devices を見て、ANDROID_SERIAL で 1 台を選ぶ" >&2
    exit 2
  fi
}

latest_jpg() {
  local day
  day=$(sh_ "ls $ROOT_ON_DEVICE" | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' | sort | tail -1)
  [ -n "$day" ] || { echo ""; return; }
  echo "$day/$(sh_ "ls $ROOT_ON_DEVICE/$day" | grep '\.jpg$' | sort | tail -1)"
}

crashed_services() {
  sh_ dumpsys accessibility | first 'Crashed services'
}

latest_exit() {
  sh_ dumpsys activity exit-info $PKG | awk '/timestamp=/ && !f { sub(/^ +/, ""); t=$0; f=1; next } f==1 { sub(/^ +/, ""); print t " " $0; f=2 }'
}

doctor() {
  require_device
  local pid enabled wake
  pid=$(sh_ pidof $PKG || true)
  enabled=$(sh_ settings get secure enabled_accessibility_services)
  wake=$(sh_ dumpsys power | first 'mWakefulness=')
  {
    echo "time: $(date '+%F %T')"
    echo "version: $(sh_ dumpsys package $PKG | first versionName) $(sh_ dumpsys package $PKG | first lastUpdateTime)"
    echo "pid: ${pid:-（なし）}"
    echo "enabled_has_capture: $(grep -qE "$PKG/(\.|$PKG\.)CaptureService" <<<"$enabled" && echo yes || echo no)"
    echo "$(crashed_services)"
    echo "$wake"
    echo "latest_jpg: $(latest_jpg)"
    echo "latest_exit: $(latest_exit)"
  } | tee "$RUN_DIR/doctor.txt"
  local ok=1
  [ -n "$pid" ] || { echo "FAIL: プロセスが無い"; ok=0; }
  grep -qE "$PKG/(\.|$PKG\.)CaptureService" <<<"$enabled" || { echo "FAIL: アクセシビリティで有効になっていない"; ok=0; }
  grep -q "$PKG" <<<"$(crashed_services)" && { echo "FAIL: Crashed services に入っている（システムは付け直さない）"; ok=0; }
  [ $ok = 1 ] && echo "PASS: doctor" || return 1
}

capture() {
  require_device
  local secs=${1:-25} before after wake
  wake=$(sh_ dumpsys power | first 'mWakefulness=')
  before=$(latest_jpg)
  echo "before: $before ($wake)"; sleep "$secs"; after=$(latest_jpg)
  { echo "wait: ${secs}s"; echo "$wake"; echo "before: $before"; echo "after: $after"; } > "$RUN_DIR/capture.txt"
  echo "after:  $after"
  if [ -n "$after" ] && [ "$after" != "$before" ]; then
    echo "PASS: 新しい jpg が増えた"
  elif [ "$wake" != "mWakefulness=Awake" ]; then
    echo "SKIP: 画面が点いていないので撮影しないのが正しい。jpg の増加は未確認"
  else
    echo "FAIL: 画面は点いているのに ${secs}s で jpg が増えない"; return 1
  fi
}

uia_reattach() {
  require_device
  local n=${1:-5} pid0 pid1 exit0 exit1
  pid0=$(sh_ pidof $PKG || true)
  [ -n "$pid0" ] || { echo "FAIL: 始める前にプロセスが無い。doctor を先に"; return 1; }
  exit0=$(latest_exit)
  adb logcat -c
  for i in $(seq 1 "$n"); do
    echo "dump $i $(date +%T)"
    adb shell uiautomator dump /sdcard/verify-uia.xml >/dev/null 2>&1 || true
  done
  adb shell rm -f /sdcard/verify-uia.xml
  sleep 12
  pid1=$(sh_ pidof $PKG || true)
  exit1=$(latest_exit)
  adb logcat -d > "$RUN_DIR/logcat.txt"
  sh_ dumpsys activity exit-info $PKG > "$RUN_DIR/exit-info.txt"
  {
    echo "dumps: $n"
    echo "pid_before: $pid0 pid_after: ${pid1:-（なし）}"
    echo "connected: $(grep -c 'ContextCap: connected' "$RUN_DIR/logcat.txt")"
    echo "guard_skips: $(grep -c 'destroyed before start. skip' "$RUN_DIR/logcat.txt")"
    echo "fatal: $(grep -c 'FATAL EXCEPTION' "$RUN_DIR/logcat.txt")"
    echo "$(crashed_services)"
    echo "latest_jpg: $(latest_jpg)"
  } | tee "$RUN_DIR/summary.txt"
  if [ "$pid0" = "$pid1" ] && [ "$exit0" = "$exit1" ] && ! grep -q 'FATAL EXCEPTION' "$RUN_DIR/logcat.txt"; then
    echo "PASS: uiautomator のあとも落ちていない（つづけて capture で撮影の再開を見る）"
  else
    echo "FAIL: 落ちた。$RUN_DIR/logcat.txt の FATAL を見る"; return 1
  fi
}

case "${1:-doctor}" in
  doctor) doctor ;;
  capture) capture "${2:-25}" ;;
  uia-reattach) uia_reattach "${2:-5}" ;;
  *) echo "usage: $0 doctor | capture [秒] | uia-reattach [回数]" >&2; exit 64 ;;
esac
