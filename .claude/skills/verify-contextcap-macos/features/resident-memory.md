# resident-memory: 常駐中のメモリ

常駐中の phys_footprint（Activity Monitor の「メモリ」と同じ値）。撮影 1 枚ごとの画像、Vision の OCR、5 分ごとの Retention の sweep で上下する。

## Sub-features

- 5 分ごとの Retention が OCR 済みキーの集合を作る（変更前は ocr.sqlite の全行、82 万件で 115MB）
- backlog の消化中は 1 つのブロックの中で全部を OCR するので、autorelease された物が消化の終わりまで残る。1 枚ごとに pool を空にする案は 2026-12-05 に試して入れなかった（ピークは 5 組とも約 22MB 下がったが、消化直後の値が 5 組とも約 80MB 上がった）

## How to get to it (user POV)

Activity Monitor の「メモリ」列で ContextCap を見る。

## Driving it with verify-macos.sh

```bash
# 1 つのビルドを測る
S=.claude/skills/verify-contextcap-macos/scripts/verify-macos.sh
$S launch m macos/build/ContextCap.app --clone && $S mem m 400 5; $S stop m

# 2 つのビルドを同時に起動して比べる（5 組）
scripts/mem-ab-macos.sh /tmp/base/macos/build/ContextCap.app macos/build/ContextCap.app 5 400

# OCR の消化だけを比べる
macos/scripts/mem-ocr-ab.sh /tmp/src-base macos/Sources/ContextCap 30 5

# 本人の常駐アプリを読むだけで測る（アプリには触れない）
scripts/mem-sample-macos.sh $(pgrep -f /Applications/ContextCap.app/Contents/MacOS/ContextCap) 900 5 /tmp/live.csv
```

## Gotchas

- 1 回の `vmmap` に 1 秒以上かかる。間隔は 3 秒以上にする
- OCR の進み具合で footprint が大きく変わる。比べるときは同時に走らせ、`summary.txt` の frames の増え方がそろっているかを見る
- ピーク（`Physical footprint (peak)`）はプロセスの一生での最大値。起動直後の reconcile も含む
