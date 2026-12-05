# ContextCap macOS の確認の地図

メニューバー常駐の撮影と OCR の確かめ方の一覧。手順は機能ごとのファイルにある。台本は `../scripts/verify-macos.sh`。

## 前提

- `SKIP_INSTALL=1` でビルドした `macos/build/ContextCap.app`（Developer ID 署名）
- 画面が点いていてロックされていない（撮影の判定に要る）
- `doctor` が PASS

## 機能

| ID | ファイル | 何を確かめるか |
|---|---|---|
| capture-ocr | `capture-ocr.md` | 5 秒ごとに jpg が増え、撮った直後に OCR されて frames の行が増える |
| backlog-reconcile | `backlog-reconcile.md` | 起動時に DB に無い jpg を拾い、backlog として OCR する |
| resident-memory | `resident-memory.md` | 常駐中の phys_footprint。2 つのビルドを同じ条件で比べる |
