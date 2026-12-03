# capture-loop: 撮影が続いている

画面が点いている間、`CaptureService` が 10 秒（`INTERVAL_MS`）ごとに `<root>/YYYY-MM-DD/HHmmss_SSS.jpg` を書く。

## Sub-features

- 情報のない画面（DRM・AOD）は保存されず `blackouts.jsonl` に区間だけ残る
- 除外指定したアプリの前面では撮らない
- 一時停止中は撮らない（SharedPreferences の `Paused`）

## How to get to it (user POV)

アクセシビリティで ContextCap を有効にすると、何も操作しなくても撮り始める。

## Driving it with verify-android.sh

```bash
S=.claude/skills/verify-contextcap-android/scripts/verify-android.sh
$S doctor && $S capture 25
```

## Gotchas

- 画面が消えていると撮らない。SKIP は未確認として報告する
- 前面が除外アプリ・保護された画面だと、正しく動いていても jpg が増えない。そのときは `adb logcat -s ContextCap` と `apps.jsonl` の更新を見る
- 一時停止中も増えない。アプリ画面のスイッチは本人の操作なので勝手に切り替えない
