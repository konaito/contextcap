# 過去の不具合の property test

これまでに直した不具合を1件ずつ property test にした。試験は入力を生成して、直した後の性質が崩れないことを確かめる。各試験は、直す前のコードに戻すと落ちることを確かめてある。

## 流し方

```bash
cd macos && swift test                       # macOS（swift-testing + swift-property-based）
cd android && ./gradlew :app:testDebugUnitTest :sub:testDebugUnitTest   # Android（kotest-property）
./tests/property/run.sh                      # Python（hypothesis。uv が一時環境に入れる）
./tests/property/revert-check.sh             # 全部の試験を、直す前に戻して落ちるか見る（R は macOS と Python、A は Android）
```

`revert-check.sh` は使い捨ての worktree（`~/Documents/contextcap.wt/bugprop-revert`）で1件ずつ修正の hunk を戻し、その試験だけを流す。出力は本体 checkout の `artifacts/bug-property-tests/` に残る。試験が通ってしまったら終了コードが 1 になる。Android の戻し方は `android-reverts/<名前>.patch` に差分で置いてある。macOS と Python の 12 件（R1〜R12）は約 5 分かかった（2026-12-05 に 1 回測った値。R13、R14 と Android の分は測っていない）。

試験は一時ディレクトリと合成データだけを使う。`~/ContextCap/`、`ocr.sqlite`、端末内の記録は開かない。

## 道具

| 言語 | 選んだもの | ライセンス | 最終リリース | 選ばなかったもの |
|---|---|---|---|---|
| Kotlin | kotest-property | Apache-2.0 | 6.2.7（2026-11-11） | jqwik（EPL-2.0、JUnit Platform が要る。既存の試験は JUnit4）、junit-quickcheck（MIT、最後の版が 1.0 で 2024-11 以降更新なし） |
| Swift | swift-property-based（x-sheep） | MIT | 2.1.0（2026-11-25） | SwiftCheck（MIT、最後の版が 2019-03、XCTest 前提）、swift-gen（MIT、2025-08、生成だけで縮小と実行器が無い） |
| Python | hypothesis | MPL-2.0 | 6.170.28（2026-12-04） | 候補なし（定番） |

swift-property-based は利用者が少ない（GitHub の星 26）。swift-testing の上で動き、縮小を持つ候補がほかに無かった。

## 拾い方

読んだ範囲は次のとおり（2026-12-05、main は 8c2f5b7）。

- コミット: `git log --all` の 90 件の題と、本文のあるコミットの本文全部
- PR: 30 件（#1〜#32 のうち #18 と #28 は issue）の題。本文は 11 件（#4, 8, 10, 13, 17, 20, 22, 24, 26, 27, 29）を全文で読み、残り 19 件は不具合を示す語（直す、修正、誤、壊れ、落ち、消え、止まる、外れ、原因など）を含む行に絞って読んだ
- issue: 2 件（#18、#28）の題。#18 は PR #19 の本文で中身を読んだ

fix・修正・直す を含むものに加え、feat や docs や build の本文で直したと書かれているものも拾った。1 つのコミットに複数の不具合が入っているもの（3ccd622 など）は分けて数えた。初回コミット（8dfe14f）より前に直した不具合は、README と CLAUDE.md の記述から拾った。これらは直す前のコードが git に無いので、直す前の動きを README の記述から小さく再現して落ちるかを見た。

## 一覧

「直す前で落ちたか」の欄の R と A の番号は `revert-check.sh` の番号で、出力は本体 checkout の `artifacts/bug-property-tests/<番号>.txt` にある。

### 試験にしたもの

| # | コミット（PR） | 症状 | 原因 | 試験 | 直す前で落ちたか |
|---|---|---|---|---|---|
| 1 | 98e9ba3（#2） | macOS で OCR に失敗した画像が、保持期間を過ぎると消えた | `indexedKeys()` が failed の行も返した | `OCRFailedRowPropertyTests.retentionKeepsImagesWhoseOCRFailed` | 落ちた（R1） |
| 2 | a3a2269（#4） | Android で容量が上限に達した後、撮影ごとに全走査が積まれ、CPU 1 コアの 82% を使い続けた | Retention が上限ちょうどまでしか消さず、次の 1 枚でまた超えた | `RetentionBudgetProperty`（上限を超えたら targetBytes まで下げる） | 落ちた（A1）。`StatsStore.recordDeletion` は直す前に無く、今のコードで rescan と一致するのを見ただけ |
| 3 | 447d825（#4） | Android のホーム画面が裏に回っても 1 コアを使い続けた | ポーリングが lifecycle を見ていなかった。あわせて `StatsStore.rescan` と `CaptureBrowser.latest` を速くした | `StatsStoreRescanProperty`（速くした rescan が素直な実装と一致する） | 直す前でも通る（A9、速度の修正で結果は同じ）。ポーリングの lifecycle は UI なので試験にしていない |
| 4 | 7e1f719（#4） | Android で同じ画像が二重に OCR の列に積まれた | enqueue と reconcile が同じ画像を拾った | `OcrIndexerQueueProperty`（pendingCount は異なるファイルの数） | 落ちた（A5）。試したのは enqueue 側だけ。reconcile は `android.util.Log` を通るので JVM で動かせない |
| 5 | aa80f10（#8） | Android で OCR に失敗した画像と、`ocr.jsonl` の行が途中で切れた画像が消えうる | 削除の判定が `indexedStems`（failed と切れた行を含む）だった | `RetentionOcrGuardProperty` | 落ちた（A2）。縮めた反例は failed の行。切れた行だけの画像が直す前に消えるかは個別に見ていない |
| 6 | 3ccd622（#10） | Android の RemoteServer が合鍵なしで全履歴を返し、同じ端末の他アプリからも読めた | 認証も接続元の確認も無かった | `RemoteServerAuthProperty`（合鍵が違えば 401、自端末なら 403） | 落ちた（A3: 認証を常に通す、A4: 自端末の確認を外す）。403 は loopback からだけ見た |
| 6b | 3ccd622（#10） | RemoteServer が要求行とヘッダを上限なしで読んだ（Codex Security の指摘） | `BufferedReader.readLine` は改行が来るまで溜める | `RemoteServerAuthProperty`（上限を超える要求行とヘッダは正しい合鍵でも 200 にならない） | 落ちた（A14。上限の確認を外した読み方を手で再現した） |
| 7 | 163efe0（#13） | スリープ復帰後に Vision が壊れ、再起動まで全件 failed になった（4 日で 16,698 枚） | 失敗が続いても何もせず、reconcile も failed を読み直さなかった | `OCRFailedRowPropertyTests.reconcileRetriesFailedRows`、`OCRStuckRelaunchPropertyTests.indexerReportsStuckForFreshFailuresOnly` | 落ちた（R2、R3）。自己再起動のコマンドそのものは動かしていない |
| 8 | 65529c1（#19、#18） | 再起動が 1 時間の制限で見送られた後、二度と再起動せず 2 時間 OCR が止まった | 知らせがしきい値に達した 1 回だけだった | `OCRStuckRelaunchPropertyTests.streakFiresOnEveryMultipleOfThreshold` ほか | 落ちた（R4） |
| 9 | d60ef12（#22） | 分割画面の最上段の行が左右のペインで 1 行につながり、ペインの行が交互に並んだ | 破片をつなぐ判定が、境目が行の上下両方へ延びることを求めた | `OCRLayoutPaneTopPropertyTests.piecesAcrossADividerAreNeverJoined` | 落ちた（R5） |
| 10 | e1a0c4b、2eb1c23 | skills.md と README の検索例を打つと `no such table: shots_fts` で落ちた | schema 2（#17）で shots_fts をなくした後も例が古かった | `DocumentedSQLPropertyTests.documentedSearchesFindExactlyTheFramesWithTheTerm` | 落ちた（R9、R10） |
| 11 | 8d3bade（#26） | 決済アプリの前面で ContextCap を ON に戻し、25 時間撮影が止まった | 最後の RESUMED を前面とみなした。ホームへのスワイプを途中でやめるとランチャーの記録だけが入る | `ResumedActivitiesModelProperty`（インスタンス単位の正解と一致する） | 落ちた（A8）。当時の判定は ResumedActivities が無いので、試験の中に `LegacyLastResumedJudge` として再現した |
| 12 | 3f808a5（#26） | 同じクラスの別インスタンスの入れ替わりで前面を見失った | STOPPED で一律に外した | 同上 | 落ちた（A7）。3f808a5^ の ResumedActivities に差し替えた |
| 13 | 0154f1f（#27） | 時計アプリの数時間後の操作が数えられず、起床の時刻がずれた | 時計の直後の 1 行を時間に関係なく捨てた | `test_screentime_alarm.py` | 落ちた（R11） |
| 14 | 1f84bc4（#29） | a11y が外された後の初期化で RejectedExecutionException になり、撮影が止まった | 終了済みのインスタンスと worker で処理を続けた | `OcrIndexerQueueProperty`（shutdown の後は例外が外に出ない） | 落ちた（A6）。CaptureService の destroyed の競合は Robolectric が無いので試験にしていない |
| 15 | 82dce96（#31） | LP を Pages のサブパスに出すと、ルート始まりのパスが 404 になる | `/icon.svg` などルート始まりで書いていた | `test_lp_paths.py`（全ファイルを全件で検査。生成はしない） | 落ちた（R12） |
| 16 | 初回コミットより前 | Android で前面アプリが `com.android.systemui` に張り付き、7 日分で 37% が誤帰属した | シェードとキーボードは開いたときだけイベントが来る | `OverlayPackagesProperty`（前面の決め方は `OverlayPackages.nextForeground` に切り出し、CaptureService がそれを呼ぶ） | 直す前のコードは git に無い。README から直す前の動き（パッケージ名をそのまま前面にする）を `nextForeground` に当てて落ちた（A10） |
| 17 | 初回コミットより前 | ダークモードの画面が「情報のない画面」として捨てられる | 黒いピクセルの割合で判定した | `FrameBlacknessPropertyTests`（macOS）、`FrameBlacknessProperty`（Android） | 直す前のコードは git に無い。割合で判定する関数を再現して落ちた（R8、A11） |
| 18 | 初回コミットより前 | 再圧縮でファイルが作り直されると撮影時刻と古い順が狂う | 撮影時刻をファイル属性から読んだ | `CaptureFilePathPropertyTests`（macOS）、`CaptureFilePathProperty`（Android） | 直す前のコードは git に無い。属性から読む形に差し替えて落ちた（R6、A12） |
| 19 | 初回コミットより前 | `.g1` の付いた 24,148 枚で、撮影時刻と OCR の同一性が読めなくなる | `.gN` 接尾辞を知らないパース | 同上 | 直す前のコードは git に無い。接尾辞の表を空にして落ちた（R7、A13） |
| 20 | 6fb590b（#11） | macOS で一時停止してもキー記録が止まらず、一時停止中の全部のキー入力を記録した。メニューは「アクセシビリティ権限が必要」と出し、許可の案内も出した | 一時停止と再開が撮影だけを止めて動かしていた | `RecordingTogglePropertyTests`（判定は `RecordingToggle` に切り出した） | 落ちた（R13: キー記録を止めない、R14: 一時停止中の表示と案内）。AppDelegate が操作を順に実行するところは試験していない |
| 21 | ブランチ fix-android-38-40-42-44（#40） | Android で、数値の欄で途切れた `ocr.jsonl` の行に次の行が続くと、途切れた行の画像が消えうる | `OcrLog.parseFlatObject` が文字列でない値を `,` まで読み、2 行を 1 件として読んだ | `RetentionOcrGuardProperty`（切れた行の後ろに次の行を続ける形を戻した）、`InvariantOcrLogTest` の `O3` | 落ちた（直す前のコードで流した。出力は本体 checkout の `artifacts/fix-android-38-40-42-44/40-red.txt`）。revert-check.sh には足していない |
| 22 | ブランチ fix-android-38-40-42-44（#38） | Android の `blackouts.jsonl` で、end の無いまま start が 2 行続く | `BlackoutLog` の状態がメモリだけで、サービスの作り直しで消えた | `InvariantLogsTest` の `L1 L2`（作り直しを挟む）、`BlackoutLogTest` | 落ちた（`38-red.txt`）。revert-check.sh には足していない |
| 23 | ブランチ fix-android-38-40-42-44（#42） | Android の `FrameBlackness` が、width × height が Int を超えると配列の外を読む | 大きさの検査の掛け算が Int で桁あふれした | `InvariantFrameBlacknessTest` の `B3` | 落ちた（`42-red.txt`）。revert-check.sh には足していない |

### 直す前への戻し方の内訳

試験にした 21 件（1〜20 と 6b）のうち、直す前で落ちるのを見たのは 20 件。戻し方は 4 通りある。21〜23 は、直す前のコードで試験を先に書いて落ちるのを見てから直したもので、戻し方の内訳には入れていない。

- 製品のコードの修正の hunk を戻した（11 件）: 1、2、4、5、6、6b、7、8、9、14、20。6b は直す前の読み方を、上限の確認を外す形で手で再現した。20 は AppDelegate から切り出した `RecordingToggle` に、6fb590b の前の判定を当てた
- 直す前のコミットのファイルに差し替えた（4 件）: 10、12、13、15
- 直す前の判定を試験の中に関数として再現した（1 件）: 11。当時は ResumedActivities 自体が無い
- 履歴より前の 4 件（16〜19）は、README の記述から直す前の動きを再現した。macOS と Android の CaptureFile と FrameBlackness と OverlayPackages は製品のコードを書き換え、Android の FrameBlackness の一部は試験の中の関数を差し替えた

3 の 447d825 は速度の修正で、直す前でも結果が同じなので通る。

### 試験にしなかったもの

| コミット（PR） | 内容 | 理由 |
|---|---|---|
| 93f3185（#9） | Gradle の配布物の SHA-256 を固定した | ビルドの供給経路の設定で、生成する入力が無い |
| 6fb590b（#11）のログイン項目 | 初回起動でログイン項目に勝手に登録した | 登録する関数ごと消した修正で、残っている判定が無い。一時停止の分は 20 で試験にした |
| 5c704a8 | README の誤記（macOS も黒画面を捨てる） | 文書の誤りで、コードの不具合ではない |
| b24b3ea（#25）、52da561 | 署名の鍵が作り直され、端末の版に上書きできなくなった | 署名とインストールの手順。install.sh を試すには偽の adb が要り、端末を触らない決まりと合わない |
| 36dc2bf | sub のアイコンが本体の新デザインと別物になっていた | 見た目の判断 |
| #17 の開発中 | OCRStore を REPLACE に戻すと落ちる | main に入る前に見つけて直したもので、壊れた版が main に無い |
| dfac6c0（#12） | ad-hoc 署名だと再ビルドのたびに画面収録とアクセシビリティの許可が外れた | 署名とキーチェーンと TCC の設定で、生成する入力が無い |
| 988142b（#7）、81b0ffb（#5） | 画像が消えた後も残っている文字の期間が画面に出なかった | 表示の追加で、UI の試験の道具が無い |

### 一部だけ試験にしたもの（残りの部分）

| コミット（PR） | 試験にしていない部分 | 理由 |
|---|---|---|
| a3a2269（#4） | sweep を二重に積まない、容量の sweep は 10 分あける | CaptureService の中の処理で、AccessibilityService は JVM で動かせない（Robolectric が無い） |
| 3ccd622（#10） | 既定でオフ、接続数の上限（処理中 2 + 順番待ち 6） | 既定オフは CaptureService と画面の処理。接続数の上限は既存の `RemoteServerTest` の例で確かめていて、並行接続のタイミングに頼るので property にすると不安定になる |
| 163efe0（#13） | 再起動のコマンド、1 時間に 1 回の制限（`OCRRelaunchPolicy`） | コマンドはアプリを終了させる。制限は再発を止める性質ではなく、再起動を抑える仕組み |
| 8d3bade（#26） | ロック画面の間は ON に戻さない、sub 以外が OFF にしたら通知する、更新後に監視を起こし直す | GuardianService と BootReceiver の処理で、JVM で動かせない |
| 1f84bc4（#29） | CaptureService の destroyed の確認と、handler の積み残しを外す処理 | 同上 |

## 試験の中で見つけたもの

A は #40 で直した。ほかは直していない。

| # | 場所 | 中身 | 確かめた範囲 |
|---|---|---|---|
| A | Android `OcrLog.parseLine` | 数値の途中で切れた行の後ろに改行なしで次の行が続くと、前の行の t と次の行の status と text を組み合わせて 1 行として読む。`textSecuredStems` が切れた行の画像を「文字が確定した」とみなし、Retention が消す。直した（#40、一覧の 21）。生成器にこの形を戻した | 一時的な JVM の試験で、切れた行の画像 `120000_000.jpg` が `textSecuredStems` に入り、`Retention.sweep` で消えるのを見た（deleted=1）。書き込みの途中で落ちた後に追記したとき、この形になる。当時は生成器からこの形を外した |
| B | Android `StatsStore.rescan` | 正規表現に合うが日付として無効な名前（`2026-13-01/250000_000.jpg`）が文字列順で最新になると、lastDate が null になる。447d825 の前は更新時刻で埋まっていた | 撮影が作る名前では起きない。生成器から外した |
| C | sub `ResumedActivities` | PAUSED を経ない STOPPED（実機で 10 日に 73 件）をモデルに足すと、今のコードでも落ちる（#44、判断待ち）。途中のスワイプで STOPPED の来ない PAUSED が残り、10 秒以内に同じクラスの別インスタンスが PAUSED を経ずに STOPPED になると、RESUMED が 1 つ残る。決済アプリで起きると OFF のまま残り、記録が止まる | モデル上の反例（`artifacts/bug-property-tests/probe-sub-direct-stop.txt`）。反例を出したのは Android 担当の子で、ここでは流し直していない。実機で起きるかは確かめていない |
| D | Android `CaptureFile` | `.g4` 以上は剥がさない | 接尾辞の表が g1〜g3 だけなので設計どおり |
| E | Android `OcrIndexer.reconcile` | shutdown の後に呼ぶと RejectedExecutionException を投げる | 今は main thread の onServiceConnected からしか呼ばれず、起きない |
