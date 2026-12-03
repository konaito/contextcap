# a11y-reattach: 外されても落ちずに戻る

UiAutomation（`adb shell uiautomator dump`、UI テスト）が登録されるたびに、システムは他の a11y サービスを外し（`onDestroy`）、終わると付け直す（新しいインスタンスの `onServiceConnected`）。同じプロセスのまま付け外しがくり返される。

2026-12-03 まで、`onServiceConnected` の `StatsStore` 走査（約 3.4 秒）の間に外されると、走り切った初期化が死んだインスタンスで `start()` を呼び、`takeScreenshot` が終了済みの executor に失敗を投げて `RejectedExecutionException` で落ちていた。落ちたサービスは `Crashed services` に入り、システムは付け直さないので撮影が止まったままになった。

## Sub-features

- 初期化の後段を捨てる（logcat の `destroyed before start. skip`）
- 付け直し後に撮影へ戻る

## How to get to it (user POV)

本人は操作しない。別のツールやエージェントが端末で uiautomator を叩いたときに起きる。

## Driving it with verify-android.sh

```bash
S=.claude/skills/verify-contextcap-android/scripts/verify-android.sh
$S doctor && $S uia-reattach 5 && $S capture 25
```

## Gotchas

- 窓は付け直しから最初の撮影までの数秒。dump は 1 回約 2.5 秒なので、続けて 5 回打つと当たる（修正前の版では 4 回目で落ちた）
- `guard_skips` が 0 の回は窓に当たっていない。落ちなかったことの証拠として弱いので、回数を足すか打ち直す
- dump は Bitwarden などの他の a11y サービスも外す。必要な回数だけにする
