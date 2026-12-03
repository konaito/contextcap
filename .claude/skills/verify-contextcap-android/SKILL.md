---
name: verify-contextcap-android
description: ContextCap の Android 版（android/、CaptureService）の撮影が端末で動いているかを adb だけで確かめる。プロセス、アクセシビリティの状態（Crashed services）、最新の撮影ファイル、uiautomator のあとの復帰を見る。Android 版を端末に入れた後、撮影が止まった・落ちたと言われたとき、CaptureService のライフサイクルを変えたときに使う。
---

# ContextCap Android の撮影を確かめる

対象は端末で常駐する `CaptureService`（AccessibilityService）。画面は無く、確かめるものはプロセス、システムの a11y の状態、端末内の撮影ファイルの名前（= 撮影時刻）。

台本は `scripts/verify-android.sh`。証拠は本体の checkout の `artifacts/verify-android/<時刻>-<サブコマンド>/`（gitignore 済み）に残る。worktree から走らせても本体側に置く。

## 守ること

- **端末の撮影データを消さない・動かさない・取り出さない。** 台本は `ls` でファイル名を読むだけ。画像と `ocr.jsonl` は PII
- **`adb uninstall` をしない。** `INSTALL_FAILED_UPDATE_INCOMPATIBLE` が出ても。手順は `android/README.md` の「署名の鍵が変わったとき」
- 端末は本人が普段使っている実機。設定アプリを開くなど、端末の前面を動かす操作は要るときだけにする
- `uia-reattach` は `uiautomator dump` を打つ。これは本人の端末で他の a11y サービス（Bitwarden など）も外す。比較に要る回数だけ走らせる

## Launch（端末に入れる）

```bash
cd android
./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell appops set app.imichat.contextcap ACCESS_RESTRICTED_SETTINGS allow
```

`./scripts/install.sh` も同じことをして最後に設定アプリを開く。すでに有効なら、開く手順は要らない。
上書きインストールでシステムは a11y サービスを付け直す（「Crashed services」からも外れる）。準備完了の目安は `adb logcat -s ContextCap` の `connected. root=...` と、その数秒後の最初の jpg。

## Doctor（読むだけ）

```bash
.claude/skills/verify-contextcap-android/scripts/verify-android.sh doctor
```

PASS の条件は、プロセスがある、`enabled_accessibility_services` に `CaptureService` がある、`Crashed services` に入っていない、の 3 つ。`latest_jpg` と `latest_exit`（最後の終了理由）も出す。

`Crashed services` に入っていると、システムは自分では付け直さない。上書きインストールで戻る。`settings put secure enabled_accessibility_services` で戻すときは、先に値を読み、空でないことと他のサービス（Bitwarden、webmouse）を保つことを確かめてから書く。

## Drive

機能ごとの手順は `features/README.md` から。

```bash
S=.claude/skills/verify-contextcap-android/scripts/verify-android.sh
$S capture 25          # 25 秒待って新しい jpg が増えるか（撮影間隔は 10 秒）
$S uia-reattach 5      # uiautomator dump を 5 回続けて打ち、落ちないか
$S capture 25          # そのあと撮影に戻ったか
```

## Evidence の判定

- `capture`: 前後の最新ファイル名（`YYYY-MM-DD/HHmmss_SSS.jpg`）が変わったら PASS。画面が消えているとき（`mWakefulness` が `Awake` でない）は撮らないのが正しいので SKIP と出る。SKIP を「動いている」と読まない
- `uia-reattach`: `summary.txt` の pid が前後で同じ、`exit-info` の先頭が増えていない、logcat に `FATAL EXCEPTION` が無い、で PASS。`guard_skips` は onDestroy 後の初期化を捨てた回数（`destroyed before start. skip`）で、0 でも PASS だが、その回は危ない窓に当たっていない
- 落ちたときは `logcat.txt` の `FATAL EXCEPTION` の下のスタックと、`exit-info.txt` を見る

## Cleanup

台本が作る一時物は端末の `/sdcard/verify-uia.xml` だけで、台本の中で消す。インストールした APK は戻さない（端末の版はそのまま使う）。`artifacts/` の証拠は消さない。
