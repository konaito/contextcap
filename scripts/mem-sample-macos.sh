#!/bin/sh
# 動いている ContextCap（macOS）の phys_footprint を一定間隔で CSV に残す。読むだけで、アプリには触れない。
#
#   scripts/mem-sample-macos.sh <pid> <秒数> <間隔秒> <出力.csv>
#
# 列: 経過秒, footprint(MB), footprint のピーク(MB), RSS(MB)
# footprint は vmmap --summary の「Physical footprint」。Activity Monitor の「メモリ」と同じ値。
# 1 回の vmmap に約 1.3 秒かかるので、間隔は 3 秒以上にする。
set -eu
pid=$1; duration=$2; interval=$3; out=$4

to_mb() {  # 260.8M / 1.2G / 512K → MB
  awk -v v="$1" 'BEGIN{u=substr(v,length(v)); n=substr(v,1,length(v)-1)+0;
    if(u=="G")n*=1024; else if(u=="K")n/=1024; printf "%.1f", n}'
}

echo "t,footprint_mb,peak_mb,rss_mb" > "$out"
start=$(date +%s)
while :; do
  now=$(date +%s); t=$((now - start))
  [ "$t" -gt "$duration" ] && break
  kill -0 "$pid" 2>/dev/null || { echo "pid $pid が終わった" >&2; exit 1; }
  summary=$(vmmap --summary "$pid" 2>/dev/null)
  fp=$(printf '%s\n' "$summary" | awk '/^Physical footprint:/{print $3}')
  peak=$(printf '%s\n' "$summary" | awk '/^Physical footprint \(peak\):/{print $4}')
  rss=$(ps -o rss= -p "$pid" | awk '{printf "%.1f", $1/1024}')
  echo "$t,$(to_mb "$fp"),$(to_mb "$peak"),$rss" >> "$out"
  sleep "$interval"
done
