# backlog-reconcile: 起動時の取りこぼしの OCR

起動時に `OCRIndexer.reconcile` が撮影ルートの jpg を走査し、`ocr.sqlite` に無い（または failed の）ものを古い順に backlog に積む。backlog は fresh が空の時だけ 1 枚ずつ進む。DB のキーは jpg がある日の分だけ引く（`OCRStore.existingKeys(days:)`）。

## Sub-features

- failed の行は読み直す
- `Retention` は OCR 済みでない画像を消さない（5 分ごとの sweep）

## How to get to it (user POV)

アプリが落ちていた間の撮影は、次に起動したときに自動で OCR される。メニューに「OCR: 追いつき中 残り N 枚」と出る。

## Driving it with verify-macos.sh

```bash
S=.claude/skills/verify-contextcap-macos/scripts/verify-macos.sh
BACKLOG=50 $S launch bl macos/build/ContextCap.app --clone
sleep 10 && $S doctor bl      # frames(count) が起動時より 50 少ない値から増えていく
$S capture bl 60              # frames の行が増える
$S stop bl
```

## Gotchas

- `--clone` は 3 万枚の jpg のクローンに 10 秒ほどかかる
- 機械の負荷が高いと Vision が 1 枚 10 秒以上かかる（2026-12-05、load average 60 のとき）。増え方が遅くても止まっているとは限らない
