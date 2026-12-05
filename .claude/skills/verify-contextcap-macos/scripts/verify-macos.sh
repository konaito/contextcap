#!/usr/bin/env bash
# ContextCap macOS 版を、本人の常駐アプリと別のインスタンスで起動して確かめる台本。
# 本人のアプリ（/Applications/ContextCap.app）、~/ContextCap、~/ContextCap-analysis/ocr.sqlite には書かない。
#
#   verify-macos.sh launch <名前> <ContextCap.app> [--clone]  # 一時ルートと一時 DB で起動する
#   verify-macos.sh doctor <名前>                             # 読むだけ。プロセス・開いているファイル・最新の撮影
#   verify-macos.sh capture <名前> [秒=20]                    # 待って、jpg と frames の行が増えるか
#   verify-macos.sh mem <名前> <秒> [間隔=5]                  # phys_footprint を CSV に残す
#   verify-macos.sh stop <名前>                               # 自分が起動した pid だけ止め、一時物を消す
#
# --clone: 本物と同じ規模で動かす。~/ContextCap の jpg の木と ocr.sqlite を `cp -c`（APFS のクローン。
#          容量をほぼ使わない）で一時ディレクトリに写す。BACKLOG=N を付けると、最新の日の N 枚の frames 行を
#          消して起動時の backlog にする（既定 0 = 追いついた常駐の状態）。
#          写した画像は PII なので、stop で消す。証拠には数値とファイル名しか残さない。
#
# 上書きは起動引数（-CaptureRoot / -OCRDatabasePath。NSUserDefaults の引数ドメイン）で渡す。
# `defaults write` は bundle id が同じなので本人のアプリに効いてしまう。使わない。
#
# 証拠は本体の checkout の artifacts/verify-macos/<時刻>-<名前>-<サブコマンド>/ に残す（gitignore 済み）。
set -euo pipefail

SUB=${1:-}; NAME=${2:-}
[ -n "$SUB" ] && [ -n "$NAME" ] || { sed -n '2,10p' "$0"; exit 2; }
printf '%s' "$NAME" | grep -Eq '^[A-Za-z0-9_-]+$' || { echo "名前は英数字と - _ だけ" >&2; exit 2; }

HERE=$(cd "$(dirname "$0")" && pwd)
common=$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)
MAIN_CHECKOUT=$(dirname "$common")
REPO=$(git -C "$HERE" rev-parse --show-toplevel)
RUN_DIR="$MAIN_CHECKOUT/artifacts/verify-macos/$(date +%Y%m%d-%H%M%S)-$NAME-$SUB"
STATE=/tmp/cc-verify-macos/$NAME
REAL_DB="$HOME/ContextCap-analysis/ocr.sqlite"
REAL_ROOT="$HOME/ContextCap"

mkdir -p "$RUN_DIR"
trap 'echo "evidence: $RUN_DIR"' EXIT

pid_of() { cat "$STATE/pid" 2>/dev/null || true; }
alive() { local p; p=$(pid_of); [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }
frames() { sqlite3 -readonly "$STATE/ocr.sqlite" "SELECT count(*), sum(status='failed') FROM frames;" 2>/dev/null || echo "0|0"; }
latest_jpg() { find "$STATE/root" -name '*.jpg' -newer "$STATE/pid" 2>/dev/null | sort | tail -1; }

# 開いているファイルを見て、一時物だけを使っているか確かめる。本物を開いていたら即座に止める
check_isolation() {
  local p; p=$(pid_of)
  lsof -p "$p" -Fn 2>/dev/null | sed -n 's/^n//p' > "$RUN_DIR/open-files.txt" || true
  if grep -qF "$REAL_DB" "$RUN_DIR/open-files.txt"; then
    kill "$p" 2>/dev/null || true
    echo "FAIL: 本物の ocr.sqlite を開いていたので pid $p を止めた" >&2
    exit 1
  fi
  if grep -qF "$STATE/ocr.sqlite" "$RUN_DIR/open-files.txt"; then
    echo "isolation: OK（$STATE/ocr.sqlite を開いている）"
  else
    echo "isolation: 一時 DB はまだ開いていない（起動直後は正常。doctor でもう一度見る）"
  fi
}

case "$SUB" in
launch)
  APP=${3:-}; [ -d "$APP/Contents/MacOS" ] || { echo "ContextCap.app のパスを渡す" >&2; exit 2; }
  APP=$(cd "$APP" && pwd)
  [ "$APP" != "/Applications/ContextCap.app" ] || { echo "本人のアプリは使わない。SKIP_INSTALL=1 でビルドした build/ContextCap.app を渡す" >&2; exit 2; }
  alive && { echo "$NAME はもう動いている（pid $(pid_of)）。先に stop" >&2; exit 2; }
  rm -rf "$STATE"; mkdir -p "$STATE/root"
  if [ "${4:-}" = "--clone" ]; then
    for d in "$REAL_ROOT"/20*; do
      # grep -q で読むのをやめると pipefail で ls が 141 になるので、find -quit で見る
      [ -n "$(find "$d" -maxdepth 1 -name '*.jpg' -print -quit)" ] || continue
      mkdir -p "$STATE/root/$(basename "$d")"
      find "$d" -maxdepth 1 -name '*.jpg' -print0 | xargs -0 -J % cp -c % "$STATE/root/$(basename "$d")/"
    done
    cp -c "$REAL_DB" "$STATE/ocr.sqlite"
    [ -f "$REAL_DB-wal" ] && cp "$REAL_DB-wal" "$STATE/ocr.sqlite-wal"
    day=$(ls "$STATE/root" | sort | tail -1)
    ls "$STATE/root/$day" | sort | tail -n "${BACKLOG:-0}" | sed 's/\.jpg$//' > "$STATE/seed.txt"
    { echo "BEGIN;"; while read -r b; do echo "DELETE FROM frames WHERE day='$day' AND base='$b';"; done < "$STATE/seed.txt"; echo "COMMIT;"; } \
      | sqlite3 "$STATE/ocr.sqlite"
    echo "clone: jpg $(find "$STATE/root" -name '*.jpg' | wc -l | tr -d ' ') 枚、backlog にした $(wc -l < "$STATE/seed.txt" | tr -d ' ') 枚（${day}）"
  fi
  echo "$APP" > "$STATE/app"
  # open -n で LaunchServices から起動する。シェルから直接 exec すると、画面収録とアクセシビリティの許可が
  # 起動元のターミナル（Specter など）の分で判定され、ターミナルに許可が無いと撮影しない（2026-12-05、
  # jpg が 1 枚も増えず、tick は権限待ちで止まっていた）。open -n なら ContextCap 自身の許可が使われる
  open -n -g -a "$APP" --args -CaptureRoot "$STATE/root" -OCRDatabasePath "$STATE/ocr.sqlite"
  for _ in $(seq 1 20); do
    p=$(pgrep -f "$APP/Contents/MacOS/ContextCap -CaptureRoot $STATE/root" || true)
    [ -n "$p" ] && break
    sleep 0.5
  done
  [ -n "${p:-}" ] || { echo "FAIL: 起動したプロセスが見つからない" >&2; exit 1; }
  echo "$p" > "$STATE/pid"
  sleep 3
  alive || { echo "FAIL: 起動してすぐ終わった（log show --predicate 'process == \"ContextCap\"' で見る）" >&2; exit 1; }
  echo "pid $(pid_of) app $APP"
  check_isolation
  ;;
doctor)
  alive || { echo "FAIL: $NAME は動いていない"; exit 1; }
  check_isolation
  grep -qF "$STATE/ocr.sqlite" "$RUN_DIR/open-files.txt" || { echo "FAIL: 一時 DB を開いていない"; exit 1; }
  echo "pid $(pid_of) app $(cat "$STATE/app")"
  j=$(latest_jpg); echo "latest_jpg ${j#$STATE/root/}"
  echo "frames(count|failed) $(frames)"
  echo "PASS"
  ;;
capture)
  alive || { echo "FAIL: $NAME は動いていない"; exit 1; }
  secs=${3:-20}
  before_jpg=$(latest_jpg); before_rows=$(frames)
  sleep "$secs"
  after_jpg=$(latest_jpg); after_rows=$(frames)
  { echo "before_jpg ${before_jpg#$STATE/root/}"; echo "after_jpg  ${after_jpg#$STATE/root/}"
    echo "frames(count|failed) $before_rows -> $after_rows"; } | tee "$RUN_DIR/summary.txt"
  [ -n "$after_jpg" ] && [ "$after_jpg" != "$before_jpg" ] || { echo "FAIL: jpg が増えていない（画面ロック中は撮らない）"; exit 1; }
  [ "${after_rows%%|*}" -gt "${before_rows%%|*}" ] || { echo "FAIL: frames の行が増えていない（OCR が回っていない）"; exit 1; }
  echo "PASS"
  ;;
mem)
  alive || { echo "FAIL: $NAME は動いていない"; exit 1; }
  rows0=$(frames)
  check_isolation
  "$REPO/scripts/mem-sample-macos.sh" "$(pid_of)" "${3:?秒}" "${4:-5}" "$RUN_DIR/footprint.csv"
  rows1=$(frames)
  vmmap --summary "$(pid_of)" > "$RUN_DIR/vmmap-summary.txt" 2>/dev/null || true
  { echo "app $(cat "$STATE/app")"; echo "frames(count|failed) $rows0 -> $rows1"
    awk -F, 'NR>1{print $2}' "$RUN_DIR/footprint.csv" | sort -n | awk '{a[NR]=$1} END{print "footprint_mb median", a[int((NR+1)/2)], "max", a[NR], "n", NR}'
    tail -1 "$RUN_DIR/footprint.csv" | awk -F, '{print "peak_mb", $3}'; } | tee "$RUN_DIR/summary.txt"
  ;;
stop)
  p=$(pid_of)
  if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then kill "$p"; sleep 2; kill -0 "$p" 2>/dev/null && kill -9 "$p"; echo "stopped pid $p"; fi
  # relaunchForStuckOCR が引数なしで開き直していたら、それは本番の保存先で動いている。知らせて止める
  app=$(cat "$STATE/app" 2>/dev/null || true)
  # 台本が起動したもの（引数に一時ルートがある）は除く。引数なしで動いているのは開き直されたもの
  if [ -n "$app" ]; then
    for q in $(pgrep -f "$app/Contents/MacOS/ContextCap" || true); do
      ps -o args= -p "$q" | grep -q -- "-CaptureRoot /tmp/cc-verify-macos/" && continue
      echo "$q" >> "$RUN_DIR/leftover.txt"
      echo "WARN: $app が一時ルートなしで動いている（pid $q）。開き直しが起きた。本番の保存先に書いているので手で止める" >&2
    done
  fi
  rm -rf "$STATE"
  echo "cleaned $STATE"
  ;;
*) sed -n '2,10p' "$0"; exit 2;;
esac
