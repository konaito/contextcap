# install-update: 上書きインストール

`adb install -r` で入れ直すと、プロセスは止められ（exit-info の `PACKAGE UPDATED`）、システムが a11y サービスを付け直す。`Crashed services` からも外れる。

## Sub-features

- 署名は debug・release とも `~/.android-keystores/contextcap-debug.keystore`
- 端末内の撮影データ（`Android/data/app.imichat.contextcap/files/ContextCap`）は残る

## How to get to it (user POV)

開発者が `android/scripts/install.sh` か `adb install -r` を走らせる。

## Driving it with verify-android.sh

```bash
cd android && ./gradlew assembleDebug && adb install -r app/build/outputs/apk/debug/app-debug.apk
cd .. && S=.claude/skills/verify-contextcap-android/scripts/verify-android.sh
sleep 10 && $S doctor && $S capture 25
```

## Gotchas

- `INSTALL_FAILED_UPDATE_INCOMPATIBLE` が出ても `adb uninstall` しない。撮影データが消える
- インストールの前後で今日の jpg の枚数が減っていないことも見る（`adb shell "ls <root>/<day> | grep -c jpg$"`）
