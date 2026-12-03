# ContextCap Android の確認の地図

端末で動く撮影サービスの確かめ方の一覧。手順は機能ごとのファイルにある。台本は `../scripts/verify-android.sh`。

## 前提

- adb の端末が 1 台つながっている（ワイヤレスでもよい）
- `doctor` が PASS
- 画面が点いている（`capture` の判定に要る）

## 機能

| ID | ファイル | 何を確かめるか |
|---|---|---|
| capture-loop | `capture-loop.md` | 10 秒ごとに jpg が増える |
| a11y-reattach | `a11y-reattach.md` | UiAutomation などで外されても落ちず、付け直されて撮影に戻る |
| install-update | `install-update.md` | 上書きインストールで付け直され、撮影データが残る |
