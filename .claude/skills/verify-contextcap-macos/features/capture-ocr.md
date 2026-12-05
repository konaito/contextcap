# capture-ocr: 撮影と撮影直後の OCR

`CaptureManager` が 5 秒ごとにメインディスプレイを等倍で撮り `<root>/YYYY-MM-DD/HHmmss_SSS.jpg` に保存し、`OCRIndexer` の fresh キューに積む。OCR の結果は `ocr.sqlite` の `frames` に 1 行ずつ入る。

## Sub-features

- 情報のない画面（DRM・消灯直前）は保存されず `blackouts.jsonl` に区間だけ残る
- スリープ・ロック中は撮影に失敗し、`gaps.jsonl` に `capture_failed` が残る
- 文字の無い画面は `status = 'empty'`、Vision の失敗は `failed`

## How to get to it (user POV)

アプリを起動すると、何も操作しなくても撮り始める。メニューの「一時停止」で止まる。

## Driving it with verify-macos.sh

```bash
S=.claude/skills/verify-contextcap-macos/scripts/verify-macos.sh
$S launch cap macos/build/ContextCap.app && sleep 5 && $S doctor cap && $S capture cap 20; $S stop cap
```

## Gotchas

- 画面がロックされていると jpg は増えない。FAIL を「壊れた」と読まず、`gaps.jsonl` の `capture_failed` を見る
- 本人の常駐アプリも同じ画面を撮っている。試験インスタンスの jpg は一時ルートにだけ増える。`~/ContextCap` の増加を証拠にしない
