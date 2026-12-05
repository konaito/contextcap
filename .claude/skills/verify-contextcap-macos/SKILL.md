---
name: verify-contextcap-macos
description: ContextCap の macOS 版（macos/、メニューバー常駐の撮影と OCR）を、本人の常駐アプリとは別のインスタンスで起動して確かめる。一時ルートと ocr.sqlite の複製を起動引数で渡し、撮影（jpg の増加）、OCR（frames の行の増加）、常駐メモリ（phys_footprint）を見る。macOS 版の撮影・OCR・Retention・メモリに関わる変更をしたとき、ビルドした .app が動くかを確かめるときに使う。
---

# ContextCap macOS を確かめる

対象は `macos/` を `SKIP_INSTALL=1 ./scripts/build-app.sh` でビルドした `macos/build/ContextCap.app`。画面は NSStatusItem のメニューだけなので、確かめるものはプロセス、開いているファイル、一時ルートの jpg、一時 DB の `frames` の行、`vmmap` の footprint。

台本は `scripts/verify-macos.sh`。証拠は本体の checkout の `artifacts/verify-macos/<時刻>-<名前>-<サブコマンド>/`（gitignore 済み）に残る。worktree から走らせても本体側に置く。

## 守ること

- **本人の常駐アプリ（`/Applications/ContextCap.app`）を止めない・入れ替えない。** `build-app.sh` は `SKIP_INSTALL=1` なしで走らせると `pkill -x ContextCap` で本人のアプリを止めて上書きする
- **`defaults write app.imichat.contextcap ...` を使わない。** bundle id が同じなので本人のアプリに効く。上書きは起動引数（`-CaptureRoot` / `-OCRDatabasePath`、NSUserDefaults の引数ドメイン）で渡す。台本はそうしている
- **`~/ContextCap` と `~/ContextCap-analysis/ocr.sqlite` に書かない。** 台本は起動後に `lsof` で開いているファイルを見て、本物の `ocr.sqlite` を開いていたら即座に止める
- `--clone` は本物の jpg と DB を `cp -c`（APFS のクローン）で `/tmp/cc-verify-macos/<名前>/` に写す。PII なので `stop` で消す。証拠には数値とファイル名しか残さない
- 試験インスタンスは画面を撮り、キー入力も記録する（`KeyLog`）。どちらも一時ルートに書かれ、`stop` で消える
- 撮影直後の OCR が 10 回続けて失敗すると、アプリは `relaunchForStuckOCR` で**引数なしで**開き直す。そうなると本番の保存先で動く。`stop` は一時ルートなしで動いている同じ .app のプロセスを見つけたら WARN を出す。出たら pid を確かめて手で止める

## Launch

```bash
(cd macos && SKIP_INSTALL=1 ./scripts/build-app.sh)
S=.claude/skills/verify-contextcap-macos/scripts/verify-macos.sh
$S launch t1 macos/build/ContextCap.app            # 空の一時ルートと空の DB
BACKLOG=200 $S launch t1 macos/build/ContextCap.app --clone   # 本物と同じ規模。最新の日の 200 枚を未 OCR にする
```

準備完了の目安は `isolation: OK`（一時 DB を開いている）。起動直後は `まだ開いていない` と出ることがあるので、数秒後に `doctor` で見る。画面収録とアクセシビリティの許可は、Developer ID で署名した同じ identifier のビルドなら本人のアプリの許可がそのまま効く（2026-12-05 に確認）。ad-hoc 署名だと許可を求めるダイアログが出るので、そのときは止めて本人に聞く。

## Doctor（読むだけ）

```bash
$S doctor t1
```

PASS の条件は、プロセスがある、一時 DB を開いている、本物の DB を開いていない、の 3 つ。`latest_jpg`（起動後に撮った最新）と `frames(count|failed)` も出す。

## Drive

機能ごとの手順は `features/README.md` から。

```bash
$S capture t1 20        # 20 秒待って、jpg と frames の行が増えるか
$S mem t1 400 5         # 400 秒、5 秒ごとに footprint を取る（5 分ごとの Retention を 2 回含む）
$S stop t1
```

2 つのビルドのメモリを比べるときは `scripts/mem-ab-macos.sh`（この台本で A と B を同時に起動して測る）を使う。OCR の消化だけを切り出して比べるときは `macos/scripts/mem-ocr-ab.sh`。

## Evidence の判定

- `capture`: 起動後の最新 jpg が変わり、`frames` の行数が増えたら PASS。画面がロック中・スリープ中は撮らない（`gaps.jsonl` に `capture_failed`）ので FAIL になる。そのときは画面を点けてやり直す
- `mem`: `summary.txt` に footprint の中央値・最大・ピーク（`vmmap` の `Physical footprint (peak)`）と、計測の前後の `frames` の行数が出る。行数が増えていなければ OCR が回っていないので、その回の数字は使わない
- `open-files.txt` に `~/ContextCap-analysis/ocr.sqlite` が無いこと

## Cleanup

```bash
$S stop t1
```

自分が起動した pid だけを止め、`/tmp/cc-verify-macos/t1/` を消す。`artifacts/verify-macos/` の証拠は消さない。最後に `pgrep -lf MacOS/ContextCap` で、残っているのが本人の `/Applications/ContextCap.app` だけかを見る。
