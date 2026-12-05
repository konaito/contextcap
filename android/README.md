# ContextCap Android

あとで解析するための画面記録を溜めておく常駐スクリーンショットレコーダー、Android 版。
10 秒に 1 回、画面全体を撮影してローカルに溜め続けるだけのアプリ。

macOS 版（`../macos/`）と同じ思想で、スマホ利用文脈のデータを取ることが目的。

- クリック・入力・送信などの操作は一切しない。撮って保存するだけ
- 外部への送信なし。**すべてローカル保存**
- 回収は Tailscale 経由の `curl`（読み取り専用の HTTP サーバーを持つ）か `adb pull`

## 何をするか

| 項目 | 仕様 |
|------|------|
| 撮影間隔 | 10 秒（`CaptureService.INTERVAL_MS`） |
| 撮影対象 | デフォルトディスプレイ全体 |
| 撮影手段 | `AccessibilityService.takeScreenshot()`（API 30+） |
| 保存形式 | JPEG **常に等倍 quality 75**（適応圧縮は 2026-08-18 に廃止） |
| 保存先 | `<外部ストレージのアプリ領域>/ContextCap/YYYY-MM-DD/HHmmss_SSS[.gN].jpg` |
| 容量上限 | **10GB**。再圧縮せず、14 日超と超過分を古い順に削除 |
| OCR | 充電中に ML Kit（日本語）。テキストは `<day>/ocr.jsonl` |
| 重複スキップ | なし（解析用途なので間引かず全部残す） |
| 画面 OFF 中 | 撮影停止（スマホは 1 日の大半が画面 OFF のため） |
| UI | Jetpack Compose + Material 3 Expressive。ホーム・全画面ビューア・文字の 3 画面。**常駐通知なし** |
| 自己観測 | ContextCap 自身も撮る。止めたければ「アプリ別」から除外指定する |
| 前面アプリ | 切り替わった時だけ `apps.jsonl` に 1 行残す。通知シェード・キーボードは前面扱いしない |
| 情報のない画面 | DRM 保護・AOD は保存せず、区間だけ `blackouts.jsonl` に残す |
| アプリ別 | 枚数・容量の集計、アプリ単位の一括削除、アプリ単位の撮影除外、名前での絞り込み |
| 撮影しないアプリ | 一覧の先頭に別グループで固定。**画像が 0 枚でも消えない**（消すと解除できなくなる） |
| APK | release 16MB（2026-08-20 実測。うち ML Kit の日本語 OCR が 14MB）。R8 必須で dex は 2.6MB |
| lint | debug / release とも 0 件 |

保存先の実パス:

```
/storage/emulated/0/Android/data/app.imichat.contextcap/files/ContextCap
```

命名規約は macOS 版と**完全に同一**なので、回収後の解析スクリプトが両プラットフォームに効く。

## なぜ MediaProjection ではないのか

Android で画面を撮る標準ルートは MediaProjection だが、**この用途では使えない**。

- **Android 15 QPR1 以降、デバイスがロックされると screen projection は自動停止する。**
  全アプリ対象・targetSdk 非依存・opt-out なし
  （<https://developer.android.com/about/versions/15/behavior-changes-all>）
- consent トークンは 1 回限り。`createScreenCaptureIntent()` の Intent を
  `getMediaProjection()` に 2 回渡すと `SecurityException`
  （<https://developer.android.com/media/grow/media-projection>）

つまりロック解除のたびに「通知タップ → システムダイアログ承諾」の 2 タップが要る。
放置して溜め続けるレコーダーとしては破綻する。

`AccessibilityService.takeScreenshot()` はこれを全部回避する。承諾ダイアログなし、
ロックを跨いで生存、単発呼び出しなので常時 VirtualDisplay より電池も軽い。
Play ストアの審査は通らないが、配布は手動 APK なので問題にならない。

**OS 再起動を跨いでも有効なまま**で、起動後に撮影が自動再開することを確認済み
（エミュレータを強制終了 → 再起動して、アクセシビリティ設定が保持され撮影が続いた）。
MediaProjection では consent が消えるので絶対にできない挙動で、
「入れたら放っておく」運用が成立するかどうかはここで決まる。

**副次的な効果として、ForegroundService も常時通知もバッテリー最適化の除外も不要**になる。
AccessibilityService 自体が system_server にバインドされた OS 管理の常駐プロセスだから。
これがこのアプリのアーキテクチャが薄い理由。

## ビルドと導入

```bash
./scripts/install.sh
```

ビルド → `adb install` → 制限付き設定の解除 → 設定アプリを開くところまでやる。
そのあと手で以下を操作する。

1. Downloaded apps → ContextCap
2. 「Use ContextCap」をオン
3. 確認ダイアログの「Allow」をタップ

有効化すると即座に撮影が始まる。

**アクセシビリティの有効化は adb だけでは完結しない。**
`settings put secure enabled_accessibility_services` は Android 16 のエミュレータでは反映されない
（`settings get` が `null` のまま）。UI 操作が必要。
Android 17 の実機（Pixel 10 Pro Fold、2026-11-19）では、以前 UI で有効にしたことのある本体を
`settings put` で戻すと 1 秒以内に `connected.` が出て撮影が再開した。初回の有効化を adb だけで済ませられるかは未検証。

### ツールチェーン

| 項目 | 値 |
|------|-----|
| Android Gradle Plugin | 9.3.0 |
| Gradle | 9.7.0（wrapper で固定。`distributionSha256Sum` で配布物の SHA-256 も固定。上げるときは公式の値に差し替える） |
| Kotlin | **宣言しない**。AGP 9.0 以降は KGP 2.2.10 が内蔵される |
| Compose Compiler | `org.jetbrains.kotlin.plugin.compose` 2.2.10（内蔵 KGP と同じ値にする） |
| Compose | BOM 2026.08.00 + material3 **1.5.0-alpha26** |
| ビルド用 JDK | Android Studio 同梱の JBR 21 |
| compileSdk / minSdk / targetSdk | 37 / **33** / **37** |

**material3 は alpha を明示指定している。** Material 3 Expressive の API
（`MaterialExpressiveTheme` / `LinearWavyProgressIndicator` / `LoadingIndicator`）は
安定版の 1.4.0 では **internal で使えない**。1.5.0-alpha にしか入っていない（2026-08 実測）。
BOM だけ入れると 1.4.0 に解決されるので、バージョンを直接書いて上書きしている。

**compileSdk は 37 が必須。** Compose 1.12 系が要求する。SDK 37 は
`sdkmanager "platforms;android-37.0"` で入る（安定版の一覧には出ず、プレビュー扱いだが
Android 17 はリリース済み）。cmdline-tools が無ければ先に入れること。

**minSdk は 33。** 元は 30 だったが、`registerReceiver` に
`RECEIVER_NOT_EXPORTED` を渡す 3 引数版が API 33 で追加されたため、
それ未満を切って分岐を消した。切らないと自作 broadcast
（`SETTINGS_CHANGED`）が API 30〜32 で他アプリから送れる状態が残り、lint も error を出す。

**AGP 9.0 以降、`org.jetbrains.kotlin.android` を宣言するとビルドが失敗する。**

```
The 'org.jetbrains.kotlin.android' plugin is no longer required for Kotlin support since AGP 9.0.
```

古い記事の「AGP + kotlin.android を両方書く」構成をコピーしないこと。

JDK は `gradle.properties` の `org.gradle.java.home` で JBR 21 に固定している
（Homebrew の Java 26 では AGP が動かない）。
SDK の場所は `local.properties` の `sdk.dir`。マシン固有なので git 管理しない。

**release では R8 を必ず通す。** Compose は未使用コードが大量に入るため、
`isMinifyEnabled = false` のままだと APK が **23MB** になった（Compose 導入時の実測。今日は測り直していない）。
R8 + リソース shrink 有効での現在値は **1.8MB**（2026-08-16 実測。ほぼ全部が `classes.dex` の 1.6MB で、
アイコンを含むリソースは 100KB 未満）。

debug も release も、リポジトリ外の固定の鍵 `~/.android-keystores/contextcap-debug.keystore` で署名する
（`-Pcontextcap.keystore=<path>` で場所を変えられる）。個人用の道具なので、R8 を通した APK を
そのまま実機で確認・運用できる方が都合がいい。鍵の形式は debug 鍵と同じ（パスワード `android`、
別名 `androiddebugkey`）で、中身は 2026-11-04 に作られた `~/.android/debug.keystore` の写し
（SHA-256 `5E:B2:8A:56:…:3E:79:99`）。鍵が無い Mac では `~/.android/debug.keystore` に戻り、ビルドが警告を出す。

`~/.android/debug.keystore` に頼らないのは、AGP が無いと黙って作り直すから。2026-11-07 に、
11-04 に作り直された鍵でビルドした版が端末の版に上書きできなかった（`INSTALL_FAILED_UPDATE_INCOMPATIBLE`）。

### 署名の鍵が変わったとき

アンインストールすると `Android/data/app.imichat.contextcap/files` の撮影データが全部消える。
`install.sh` は署名の不一致で止まり、アンインストールはしない。入れ直すしかないときは次の順で進める
（2026-11-07 に実機で通した手順）。

1. `adb pull /sdcard/Android/data/app.imichat.contextcap/files <退避先>` で撮影データを退避する。
   設定（合鍵・除外アプリ）は `adb exec-out run-as app.imichat.contextcap tar cf - shared_prefs` で退避する
2. 端末とのファイル一覧（名前とサイズ）を突き合わせ、差分を取り込み直してからアンインストールする
3. 新しい版を入れ、`shared_prefs/contextcap.xml` を
   `adb exec-in run-as app.imichat.contextcap sh -c 'mkdir -p shared_prefs && cat > shared_prefs/contextcap.xml'`
   で戻す。アクセシビリティは手でオンにし直す
4. アプリが `ContextCap/` を作って撮影を始めてから、`adb push` で日付ディレクトリを書き戻す。
   当日分の `ocr.jsonl` / `apps.jsonl` / `blackouts.jsonl` は上書きせず、旧版の内容の後ろに新しい行をつなげる

`adb push` で置いたファイルは持ち主が shell（uid 2000）になる。それでもアプリは読めて、書き足せて、
Retention で消せる（2026-11-07 に実機で確かめた）。`run-as` からは外部領域が見えないので、
この確認は `run-as` ではできない。

## データの回収

```bash
adb pull /storage/emulated/0/Android/data/app.imichat.contextcap/files/ContextCap ./snapshot
```

`getExternalFilesDir` 配下だが、エミュレータ（Android 16 / API 36）では `adb pull` が通ることを
確認済み。実機で `Permission denied` になる場合は `MANAGE_EXTERNAL_STORAGE` を取って
`/sdcard/ContextCap/` に書く方式へ切り替える（`CaptureService.captureRoot()` を差し替える）。

なお `adb shell run-as` からこのディレクトリには**書き込めない**（`Permission denied`）。
これは run-as シェル側の制約で、アプリ自身の書き込みとは別。
動作確認は run-as ではなくアプリに書かせて行う。

### Tailscale 経由で読む（`RemoteServer`）

ワイヤレスデバッグ無しで、tailnet 上の PC から `curl` で読める。
Claude Code から端末のデータを直接見るための口。

**既定はオフ。** ホームの「パソコンから読む」をオンにすると待ち受け、合鍵入りの URL
（`http://<Tailscale のアドレス>:8642/?token=<合鍵>`）が画面に出る。「URL をコピー」で取れる。

```bash
TOKEN=...   # 画面の URL の token= 以降
curl -H "Authorization: Bearer $TOKEN" http://100.103.43.26:8642/                  # 日付ディレクトリの一覧
curl -H "Authorization: Bearer $TOKEN" http://100.103.43.26:8642/2026-10-21/       # ファイル名<TAB>バイト数
curl -H "Authorization: Bearer $TOKEN" http://100.103.43.26:8642/2026-10-21/ocr.jsonl
curl -o a.jpg "http://100.103.43.26:8642/2026-10-21/120000_000.jpg?token=$TOKEN"   # クエリでも渡せる
```

合鍵は `shared_prefs/contextcap.xml` の `RemoteToken` にある。debug ビルドなら
`adb shell run-as app.imichat.contextcap cat shared_prefs/contextcap.xml` でも読める。

`100.103.43.26` はこの端末の Tailscale アドレス。tailnet から端末を外さない限り変わらない。
ホスト名（`pixel-10-pro-fold.tail6e54b5.ts.net`）は、この Mac では引けなかった（2026-10-21）。
`dig @100.100.100.100` には答えが返るので、macOS 側の DNS 設定の問題と見ている（原因は未確認）。

- **読み取り専用。** GET（と HEAD）だけ受ける。書き込み・削除の口は無い
- **Tailscale のアドレスでだけ待ち受ける。** 0.0.0.0 では受けないので、Wi-Fi・モバイル回線側に
  ポートは開かない。Tailscale のインターフェースは `fd7a:115c:a1e0::/48`（Tailscale 固有の IPv6）を
  持つものとして探す（`TailnetAddress`）。100.64.0.0/10 だけで判定すると、
  キャリアの CGNAT アドレスを掴んでしまう
- **合鍵（端末ごとの 32 バイトの乱数）が無いと 401。** `Authorization: Bearer` か `?token=` で渡す。
  画面の「合鍵を作り直す」で替えると、古い URL はその場で使えなくなる
- **同じ端末からの接続は 403。** Tailscale のアドレスは端末自身のアドレスなので、INTERNET 権限を持つ
  他アプリが繋ぐと届いてしまう。2026-10-22 の実機で、アプリとは別の uid 2000 から `200 OK` が返ったので塞いだ
- 接続は処理中 2 + 順番待ち 6 まで。超えた分はすぐ閉じる。要求行とヘッダは 1 行 8KB・64 行・
  合計 32KB・15 秒までで、超えたら 400
- Tailscale が後から繋がった・アドレスが変わった場合は 30 秒以内に張り直す
- 撮影の一時停止とは連動しない。止めるのは「パソコンから読む」のスイッチ
- 撮影・OCR・削除とはスレッドを共有しない

## 容量管理（14 日保持・再圧縮なし）

**再圧縮はしない。** 常に等倍で撮り、充電中に OCR し、テキストを確定させてから画像を捨てる。
テキストが本体で、画像は一時キャッシュという位置づけ。

- 14 日を過ぎた画像を削除する（`Retention.DEFAULT_RETENTION_DAYS`）
- 14 日以内でも 10GB を超えたら、古い順に 9GB（上限の 90%）まで削除する
- **OCR が済んでいない画像は絶対に消さない。** 消したらテキストごと永久に失われる
- 保持期間のチェックは 1 時間ごと。容量超過のチェックは撮影直後だが、最短 10 分空ける
- sweep は多重に積まない。削除後は `StatsStore` をフルスキャンせず、消した分を差し引く

上限ちょうどまでしか消さない作りだった頃は、上限に達したあと撮影のたびに全走査が走っていた。
2026-10-04 の実機（Pixel 10 Pro Fold・43,519 枚・10GB）では 1 回の走査に約 33 秒かかり、
撮影 10 秒ごとに sweep が積まれて途切れなかった。60 秒の計測で ContextCap は CPU 1 コアの 82% を使い、
その 84% が `Retention.scan` と `StatsStore.rescan` の 2 スレッドだった（simpleperf）。
`batterystats` では充電後の推定消費 4,754mAh のうち 1,590mAh（33%）がこのアプリだった。
- 撮影時刻はファイル属性ではなく**パスから解釈する**

容量の見積り（2026-08-18 実測・1080x2400 の端末）: 1 枚 **95.3KB**。10GB に約 10.5 万枚入る。
理論最大 8,640 枚/日 でも 823MB/日 なので 12 日分、観測レート（802 枚/日）なら 130 日分。
macOS 版（1 枚 813KB / 3 日保持）とは桁が違うので、保持日数も別の値にしてある。

### なぜ段階再圧縮をやめたか（2026-08-18）

macOS 版の同一画像の統制実験（60 枚・行数分位で層化・単スレッド計測）で、再圧縮に
**実害しか無い**と分かったため。

| 段 | 平均行数 | 文字保持 | 行近似一致(>=0.85) | 平均 OCR ms |
|----|---------|---------|------------------|-----------|
| gen0（等倍） | 101.0 | 1.000 | 1.000 | 592 |
| g1 (1920/q60) | 97.3 | 0.948 | 0.751 | 575 |
| g2 (1280/q50) | 88.5 | 0.891 | 0.568 | 547 |
| g3 (800/q40) | 24.1 | 0.258 | 0.056 | 327 |

**縮小しても OCR は速くならない。** 時間は解像度ではなく行数に比例する（≒ 5.5ms/行 + 60ms）。
g3 だけ速いのは行数が 1/4 に落ちている＝読めていないから。

macOS 版では順序を間違えた結果、corpus の 39%（20,007 枚）が圧縮後の画像で OCR された。
**Android 版は 10GB に対してまだ 153MB しか溜まっておらず圧縮が一度も走っていなかったので、
同じ損失が起きる前に順序を固定できた。**

`.gN` 接尾辞の**パースは残す**（`CaptureFile.LEGACY_GENERATION_SUFFIXES`）。
既に付いたファイルが残っている環境で、読めないと撮影時刻の解釈と OCR の同一性判定が壊れる。

## OCR（充電中だけ）

`OcrIndexer` が ML Kit Text Recognition v2（日本語・bundled）で OCR し、
日付ディレクトリの `ocr.jsonl` に 1 行ずつ追記する（`apps.jsonl` / `blackouts.jsonl` と同じ規約）。

```json
{"t":"HHmmss_SSS","gen":0,"w":1080,"h":2400,"bytes":95000,"lines":25,"ms":154,"status":"ok","text":"..."}
```

- **OCR は電源につながっている間だけ回す（2026-10-04 から）。** 撮影は「保存して enqueue」で
  終わり、電源がなければ積むだけ。挿した瞬間に溜まった分から消化する
  - 判定は `BATTERY_CHANGED` の `EXTRA_PLUGGED`。`BatteryManager.isCharging` は満充電で
    false になり、一晩挿したままだと 100% で止まるので使わない
  - 消化中は 1 枚ごとに `PARTIAL_WAKE_LOCK`（timeout 60 秒）を取る。画面オフだと
    充電中でも CPU が寝るため
  - 以前の「撮影直後に OCR」は、Compactor に追い越されないためだった。Compactor は廃止済みで、
    OCR 結果を即時に読む画面も無い。`Retention` は未 OCR を消さないので、待っても失わない
  - 1 日約 3,600 枚 × 約 1.4 秒で、充電中に約 1.4 時間の OCR が要る（画面オン時の値。
    画面オフ時の速度は未計測）。充電が足りない日が続くと未 OCR が溜まり、容量を超えたら
    `blockedByOcr` に出る
  - **OCR に失敗した画像（`status: failed`）と、`ocr.jsonl` の行が途中で切れている画像も消さない。**
    削除の判断は `OcrLog.textSecuredStems`（ok / empty の行だけ）で行う。macOS が failed を
    除くのと同じ扱い。失敗した画像は読み直さないので（`indexedStems` は failed も含む）、
    残った分は `blockedByOcr` に出続ける。2026-10-21 の実機 262,780 行に failed は 0 件だった
- **キューは 2 段。** 撮影直後の分（fresh）を必ず先に処理し、サービス接続時に拾った未 OCR
  （backlog）は fresh が空の時だけ 1 枚ずつ進める。同じファイルは二重に積まない
- **並列にしない。** 単一スレッドなので同時に持つ Bitmap は常に 1 枚。1080x2400 の
  ARGB_8888 は約 10MB あり、並列化するとそのまま倍々でメモリを食う
- **Bitmap は必ず `recycle()`。** `hardwareBuffer.close()` を怠って撮影が全部落ちたのと同型の罠
- **電源が抜けたら ML Kit の recognizer を閉じる（2026-12-05 から）。** 次の OCR で作り直す。
  閉じるのは worker の上で、消化中の 1 枚が終わってから。実機の画面オン・電源なしで、
  TOTAL PSS が 178.3MB から 135.6MB に下がった（Native Heap 64.6MB → 22.7MB、5 回ずつ交互）。
  充電中は変わらない。計測は `docs/results/2026-12-05-memory.md`
- **縮小しない。** 根拠は macOS（Apple Vision）の統制実験。ただし実機 ML Kit の OCR 時間は
  `ms ≒ 1016 + 22.8 × 行数`（8/14〜20 の 25,400 枚）で、行数によらない固定費が約 1 秒ある。
  Vision の「行数に比例」とは形が違うので、ML Kit で縮小が速くならないかは**未検証**
- `conf` は持たない。macOS 側の実測で「読んだ行の平均確信度」は行数が増えるほど下がる
  非単調な値で、取りこぼし率の代理変数にならないと分かっている
- **`org.json` と `android.util.Log` を `OcrLog` で使わない。** 使うと JVM unit test から
  検証できなくなる（`BlackoutLog` と同じ理由）

### 実測（エミュレータ Android 16 / sdk_gphone64_arm64・2026-08-18）

| | 実測値 |
|---|---|
| OCR スループット | **7.7 枚/秒** |
| 撮影レート | 0.1 枚/秒（10 秒間隔） |
| 余裕 | **77 倍** |
| 1 枚あたり | 平均 129ms / 平均 13 行 |
| 追いつき | 1,701 枚を約 4 分で消化 |
| メモリ | PSS 165MB → 156MB（サステインで減少。リークなし） |
| 撮影 → OCR の遅延 | 最新 jpg と最新 OCR 行が常に一致 |

**実機ではない。** 実機（Pixel 10 Pro Fold）では約 9 倍遅かった。

### 実測（実機 Pixel 10 Pro Fold）

| | 実測値 |
|---|---|
| 1 枚あたり（8/14〜20・25,400 枚） | 中央値 1,163ms / p90 1,676ms（wall） |
| 行数との関係 | `ms ≒ 1016 + 22.8 × 行数`。行数 0〜9 でも中央値 895ms |
| 撮影に追従して OCR した時の CPU（2026-10-04・60 秒） | アプリ全体で 1 コアの約 45%。大半が `libmlkit_google_ocr_pipeline.so` |
| 充電中だけにした後・電源なし画面オン（同日・120 秒） | 1 コアの 1.6%。14 枚撮影・OCR 0 件 |
| 電源を戻した時 | 溜まった 14 枚を約 20 秒で消化。`ContextCap:ocr` の wakelock を確認 |

APK サイズは bundled モデルの分だけ増える。`abiFilters` を `arm64-v8a` に絞って
**release 15.7MB**（絞らないと 44.4MB。うち 39MB が 4 ABI 分の `lib/`）。
x86_64 のエミュレータで動かす必要が出たら `app/build.gradle.kts` に `"x86_64"` を足す（+11MB）。

実機（エミュレータ Android 16）での動作実測:

```
I ContextCap: connected. root=/storage/emulated/0/Android/data/.../ContextCap
I OcrIndexer: 追いつき対象 1701 枚
```

- 1,701 枚の未 OCR を約 4 分（7.7 枚/秒）で消化し、OCR 行数 1,725 = jpg 1,725 枚で一致
- 追いつき中も新規撮影は即 OCR され、最新 jpg と最新 OCR 行が常に一致していた
- PSS は 165MB → 156MB と減少。Bitmap の `recycle()` が効いていてリークしない

なお段階再圧縮を廃止する前は、上限を 12MB に下げると 153 枚 / 14MB → 6.6MB へ押し戻し、
採用段 `adopted=2` が永続化されて新規撮影が `.g2.jpg` になることを確認していた。
**この「撮影プロファイルの劣化」こそが廃止の理由**なので、記録として残しておく。

## 情報のない画面は保存しない

DRM 保護（`FLAG_SECURE`）の画面と AOD は、撮れても中身が真っ黒で情報がない。
2 時間の映画をそのまま撮ると 720 枚の黒い JPEG が積み上がるので、**保存せずに捨てる**。
代わりに区間だけを日付ディレクトリの `blackouts.jsonl` に残す。

```
{"t":"213040_120","state":"start"}
{"t":"231510_880","state":"end"}
```

- 変化点方式は `apps.jsonl` と同じ。状態が変わった瞬間だけ 1 行
- 日付をまたいで黒が続く場合は、翌日のファイルにも `start` を書く（日ごとに読めるようにするため）
- サービスが黒の途中で死ぬと `end` が無いまま残る。解析側は「次のイベントまで」と読む。
  プロセスが落ちて状態が飛ぶと `end` を挟まずに `start` が続くこともあるが、同じ読み方で壊れない
- 黒のまま画面が OFF になった場合、`end` は**画面が戻って最初に撮れた時刻**になる。
  OFF 中も黒区間として続いた扱いになる（撮っていないので実際に観測できていないのは同じ）
- **`apps.jsonl` への記録は黒でも続ける。** 画像が無くても「何を見ていたか」は残す価値がある

### 判定（`FrameBlackness`）

**黒いピクセルの割合では判定できない。** 真っ黒地に白文字のダークモード画面は 9 割以上のピクセルが
黒く、割合だけ見ると保護画面と区別が付かない。違うのは黒の連続性で、保護画面は広い面が丸ごと黒く、
ダークモードは文字が全面に散る。

そこで縮小デコードした画像を 8px 角の格子に割り、「セルの中に輝度 16 を超える点が 1 つも無い」
セルを数える。それが**全体の 85% 以上**なら情報なしと判定する。

85% にしているのは、**保護画面でもステータスバーとナビゲーションバーは通常どおり写る**ため
（Android 16 で実測）。全面が黒くなることは無いので 100% では判定できない。

判定は原寸ではなく長辺 160px まで落としてから行う。`Bitmap.wrapHardwareBuffer` が返す
HARDWARE config の Bitmap は CPU から直接読めないので、**エンコード済みの JPEG を読み直す**。
撮影ごとに原寸を `ARGB_8888` へコピーするより安い。

判定は保存の前に行うので、捨てるフレームはファイルにも `.tmp` にもならない。

### 既に溜まっている黒

遡って消す処理は入れていない。容量が上限に当たれば `Retention` が古い順に消すし、
まず新規の流入を止めるのが先だという判断。

## 画面

**設定画面ではなく観測ダッシュボードとして組んでいる。** 開く目的は設定を変えることではなく
「ちゃんと動いているか」を確かめることなので、主役は撮れている画像と状態に置く。

上から順に:

1. **状態**（記録中 / 一時停止中 / 止まっています）。記録中は
   `LinearWavyProgressIndicator` が次の撮影までの 10 秒を進む。
   放置していても生きていることが目に入るのが、この画面の一番の役目
2. **いま見えているもの** — 最新 1 枚をほぼ全幅で敷く。カードで囲わない
3. **ここまでの流れ** — 直近 20 枚の横スクロール帯。タップで全画面ビューアへ
4. **数字**（枚数・期間・容量・画質・保存先）は最下部に小さく。期間は「画像が残っている期間」と
   「文字が残っている期間」の 2 行に分けている。画像は容量上限で古い順に消えるが `ocr.jsonl` は消さないので、
   画像だけで数えると残っている文字が見えなくなる（2026-10-21 の実機で画像 10 日分・文字 65 日分）。
   文字の行を押すと文字の画面へ
5. **記録を止める**は目立たせない。誤って止める方が損失が大きい

部品は M3 Expressive の標準を使い、逸脱は構成と言葉でやっている
（設定項目を並べない、画像を主役にする、状態を常時見せる）。

**白ベース。** 地は純白（`#FFFFFF`）のまま沈黙させ、色を持たせるのは
「動いているか」を示す 2 箇所（記録中の緑・止まっている赤）だけにしている。
dynamic color は使わない。端末の壁紙で色が変わると記録中かどうかを色で判断できなくなるため。

**画像は切らない。** ヒーローもサムネイル帯も `ContentScale.Fit` で、
画像そのものの縦横比で表示する。`Crop` にすると上下が欠けて
ステータスバーやアプリのヘッダが見えなくなり、確認の役に立たない。
ヒーローは高さを決めて幅を比率に任せる（幅基準にすると縦長画像で画面を占有してしまう）。

**文字の画面**（`TextActivity`）は日付の一覧 → その日の文字の 2 段。同じ文字が続く間は 1 区間にまとめ
（`TextArchive.passages`）、画像が残っている区間だけ「画像」から全画面ビューアで開ける。
検索は無い（65 日分で 164MB あり、索引を持つかどうかを決めていない）。

ビューアだけは黒地のまま。画像の色を正しく見るための場所で、
白地だと明るい画像との境界が分からなくなる。

### 自分の画面も撮る

ContextCap を開いている間も撮る。`apps.jsonl` にも `app.imichat.contextcap` として残る。

撮ると直近の記録が ContextCap 自身のスクリーンショットで埋まり、ヒーローもサムネイル帯も
入れ子のフラクタルになる（macOS 版はメニューバー常駐なので起きない問題）。
一度これを嫌って撮影を止める実装にしたが、**記録の連続性が途切れる方が損**という判断で戻した。

嫌なら「アプリ別」から ContextCap 自身を除外指定すれば止まる。
特別扱いをコードに埋め込まず、他のアプリと同じ仕組みで止められる方が筋が通る。

見るための実装で気をつけている点:

- **一覧取得で全件走査をしない。** `CaptureBrowser` は日付ディレクトリ名を降順に辿り、
  必要な件数が揃った時点で打ち切る。`StatsStore` のフルスキャンは 10 万件で 5 秒（ANR 閾値）に
  達するので、閲覧のたびにそれを払うわけにはいかない
- **原寸でデコードしない。** 1080×2364 を `ARGB_8888` で読むと 1 枚 10MB 近い。
  `CaptureThumbnail` が `inJustDecodeBounds` でサイズを見てから `inSampleSize` を決める
- **表示中の Bitmap は 1 枚だけ持ち、差し替えのたびに前を `recycle()` する。**
  20 回連続で切り替えて Java Heap の増加が 164KB（誤差）、OOM 0 件を確認済み
- 探索もデコードも UI スレッドから外している
- **アプリ別の一覧は画像だけを起点にしない。** 集計は保存済みの JPG を走査して行を作るので、
  除外指定したアプリの画像を全部消すと行そのものが生まれず、一覧から消えて**解除できなくなる**
  （設定自体は `SharedPreferences` に残っているのに UI から触れない）。
  `AppUsageStats.collect` は除外セットを受け取り、0 枚でも行を返す。
  逆に**除外を解除した直後も 0 枚の行を消さない**（`HomeState.unexcludedHere`）。
  消すと気が変わっても止め直せず、同じ袋小路に入る

ビューアはスワイプではなく前後ボタンにしている。ページャを足す分の実装と、
横スクロール帯からの遷移との一貫性を考えると、ボタン 2 つで足りる。

## テスト時のパラメータ変更

macOS 版は `defaults write` で差し替えられるが、Android 版は**定数を書き換えて再ビルドする**。
Gradle の差分ビルドは数秒で終わるし、`am broadcast` を受ける debug レシーバーを置くのは
「Service を 1 個も立てない」方針と釣り合わないため。

書き換える定数は `CaptureService` の companion object に集約してある。

| 定数 | 用途 |
|------|------|
| `INTERVAL_MS` | 撮影間隔 |
| `DEFAULT_BUDGET_BYTES` | 容量上限（`Retention` の動作確認時に小さくする） |
| `RETENTION_INTERVAL_MS` | 保持期間・容量チェックの間隔 |
| `FULL_RES_QUALITY` | 保存する JPEG の品質 |
| `captureRoot()` | 保存先 |

## テスト

```bash
./gradlew :app:testDebugUnitTest
```

`CaptureFile` / `StatsStore` / `Retention` / `OcrLog` は Android 依存を持たない純粋ロジックなので
JVM unit test だけで検証できる。`Retention` は現在時刻と容量上限を外から注入する設計にして、
走査・保持判断・**未 OCR ガード**をテスト可能にしている。

`OcrLog` が `org.json` と `android.util.Log` を使わないのはこのため。使うと JVM unit test で
`RuntimeException` / `NullPointerException` になって検証できなくなる（`BlackoutLog` と同じ理由）。

撮影そのものは実機・エミュレータでしか検証できない。

## 実測で確認した範囲（2026-08-13〜14）

すべてエミュレータ（Android 16 / API 36、Medium_Phone AVD）での結果。

| 項目 | 結果 |
|------|------|
| 撮影 | 10 秒間隔。`adb pull` した JPEG に画面が写っている（1080×2400、1 枚 ~125KB） |
| 30 分連続 | 178 枚（期待値 約 180）、エラー 0 |
| メモリ | 起動後 40MB → 46MB で頭打ち。その後 5 分間 TOTAL PSS が 45618KB から動かず（Java Heap は微減）。**リークなし** |
| 画面 OFF / ON | OFF 中の増分 0、ON で再開 |
| OS 再起動 | アクセシビリティが有効なまま残り、撮影が自動再開 |
| 一時停止トグル | 停止中の増分 0、再開後は通常どおり |
| Retention | 未 OCR ガードを含め unit test 7 件 pass。OCR 済みだけ消え、未 OCR は残る |
| OCR | 1,701 枚の追いつきを約 4 分で消化、以降は撮影と 1:1 で追随 |
| `FLAG_SECURE` | **撮影は成功し、該当領域が黒塗りの画像が保存される。**撮影は止まらず、サービスも落ちない |
| unit test | 28 件 pass |

`FLAG_SECURE` の結果は当初の想定と違った。「撮影失敗になるので写らない」と考えていたが、
実際には**ファイルは保存され、中身だけが黒くなる**。プライバシー上の保護は効いているが、
**情報量ゼロの黒画像が容量を食い、解析時のノイズになる**。

中身が無いのに「暗い画面が写っている」ものとして読まれると解析結果が静かに壊れるので、
**収集データを解析に回すときは黒画像を除外する**こと。
現在は全面が黒いフレームを保存前に捨てているが、部分的に黒い画面はそのまま残る。

### 長時間停止からの復帰

検証中に、ホストの macOS がスリープしてエミュレータごと **67 分間止まった**ことがあった
（`pmset -g log` の Sleep 05:02:43 / Wake 06:10:00 と、撮影の空白 05:02:37 → 06:10:03 が一致）。

復帰後 **3 秒で撮影が自動再開**している。端末が長時間スリープして戻る状況と同じなので、
tick が死んだまま放置されないことの実証になる。

撮影間隔は 96 分間の全サンプルのうち **94% が 10.1 秒**。残りはホスト負荷による揺れで、
最大 188 秒の遅延が 1 件あった（実機ではなくエミュレータ由来の可能性が高い）。

**エミュレータで長時間検証をするときは、ホストのスリープを止めないと測定が壊れる**
（`caffeinate -i` など）。撮影の空白を見つけたらまず `pmset -g log` を確認すること。

### 大量ファイル時の UI 応答（実測して直した）

規約どおりのダミーを 8,684 件置いて `SetupActivity` の起動時間を測った。

| ファイル数 | 修正前 | 修正後 |
|---|---|---|
| 47 件 | 22ms | — |
| 8,684 件 | **470ms** | **20ms** |

修正前は 1 ファイルあたり約 0.05ms でファイル数に比例していた。外挿すると
**10 万ファイルで 5.2 秒 = ANR 閾値超え**。10 秒間隔・画面 ON 4 時間/日 なら
2 ヶ月ちょっとで到達するので、「入れたら放っておく」という想定運用そのもので踏む。

`SetupActivity` のフルスキャンを専用 executor へ逃がし、統計欄は「集計中…」を出してから
差し替えるようにした。権限状態とボタンは `SharedPreferences` を読むだけなので UI スレッドのまま。
これでファイル数に依存しなくなった。

`CaptureService` 側の `StatsStore` 生成と `rescan()` は元から worker スレッドなので影響なし。

### 実機（Pixel 10 Pro Fold / Android 17）で確認したこと

| 項目 | 結果 |
|------|------|
| 上書きインストール | `adb install -r` で**撮影データ 6,923 枚がそのまま残る**。アクセシビリティ許可も保持され、`firstInstallTime` は据え置きで `lastUpdateTime` だけ更新される |
| standby bucket | **5 = EXEMPTED**。アクセシビリティサービスなので OS がバッテリー制限から除外している |
| 折りたたみ | 開いた状態では `displayId 0` に **Inner Display が割り当たる**（2076×2152）。実際に撮れた画像も同じ解像度で、`Display.DEFAULT_DISPLAY` のままで内側が撮れる |
| `adb pull` | 通る（`MANAGE_EXTERNAL_STORAGE` 不要） |
| `RemoteServer`（2026-10-21） | Mac から Tailscale 経由で一覧・`ocr.jsonl`（4.4MB を 5.5 秒）・JPEG（117KB を 0.28 秒）が取れる。Wi-Fi 側のアドレスの 8642 番は接続拒否。`..` は 404、`DELETE` は 405 |
| `RemoteServer` と Doze | 画面オフ・電池駆動で `dumpsys deviceidle force-idle`（deep `IDLE`）にしても 3 回とも 200（0.25〜0.32 秒）。自然に Doze に入って何時間も経った後は未検証 |
| `RemoteServer` の張り直し | Tailscale を `am force-stop` すると接続できなくなり（`tun0` が消える）、起動し直すと約 10 秒で `listening on 100.103.43.26:8642` が出て 200 に戻った |

**`AccessibilityManager.getEnabledAccessibilityServiceList()` は使わないこと。**
Android 17 の実機では、有効になっていても自分自身が返ってこなかった
（Android 16 のエミュレータでは返る。**同じ APK で挙動が違った**）。
撮影は動いているのに画面が「権限がありません」と誤表示する事故になる。
`Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES` を直接読む。

**未検証**（把握したうえで残しているもの）:
- **3 時間以上の無停止稼働**。最長の無停止記録は 30 分（178 枚 / エラー 0 / メモリ平坦）。
  それ以上はホストのスリープに阻まれて測れていない。リークと停止の判定については
  「30 分無停止 + メモリが 5 分間 1KB も動かない + 67 分停止からの自動復帰」で
  足りていると判断して打ち切った
- **数十万ファイル規模での累積挙動**。g3 まで落ちた状態で 10GB を使い切ると
  50 万ファイル前後になり、フルスキャンは worker 上でも 25 秒程度かかる計算。
  統計表示が遅れるだけで撮影は止まらないが、体感が問題になるならキャッシュが要る

## 実装上の注意

- **`ScreenshotResult.hardwareBuffer` は必ず `close()` する。**
  怠るとバッファが枯渇して以降の撮影が全部落ちる（`finally` で閉じている）
- **`FLAG_SECURE` のウィンドウは黒塗りで保存される。撮影自体は成功する。**
  SDK には `ERROR_TAKE_SCREENSHOT_SECURE_WINDOW`（= 6）があるが、
  Android 16 で実測したところ**このエラーは返らず**、該当領域が真っ黒になった画像が
  そのままファイルとして残った（ステータスバーとナビゲーションバーは通常どおり写る）。
  エラー 6 を返す端末があるかもしれないので分岐は残してある。
  検証用の画面は `app/src/debug/.../SecureTestActivity.kt`（debug ビルド専用）
- レート制限は `ACCESSIBILITY_TAKE_SCREENSHOT_REQUEST_INTERVAL_TIMES_MS = 333`(ms)。
  10 秒間隔なら余裕
- 撮影ループは callback 駆動なので、`takeScreenshot` が callback を呼ばずに終わると
  二度と再開しない。`STALL_THRESHOLD_MS`（60 秒）を超えて沈黙したら tick を叩き直す
  watchdog を 5 分ごとに回している（保持期間の sweep は 1 時間ごと）
- **onDestroy の後に走る処理は `destroyed` を見て捨てる。** UiAutomation（`uiautomator dump`、
  UI テスト）が登録されるたびにサービスは外され（onDestroy）、同じプロセスで付け直される。
  `onServiceConnected` の `StatsStore` 走査（実機で約 3.4 秒）の間に外されると、走り切った初期化が
  死んだインスタンスで `start()` を呼び、`takeScreenshot` が終了済みの worker に失敗を投げて
  `RejectedExecutionException` で落ちていた。落ちたサービスはシステムが `Crashed services` に入れて
  付け直さないので、上書きインストールか有効化し直すまで撮影が止まる（2026-12-03 に実機で再現、
  dump を 5 回続けて打つと 4 回目で落ちた）。確かめ方は `.claude/skills/verify-contextcap-android`
- **OCR と削除は撮影用 worker と別スレッドで回す。** 同じ single thread executor に乗せると、
  処理中に撮影の callback が詰まって tick が止まる。ただし OCR 自体は**並列にしない** —
  1080x2400 の ARGB_8888 は約 10MB あり、並列化するとそのままメモリを食う
- `ACTION_SCREEN_ON` / `ACTION_SCREEN_OFF` は manifest 静的登録できない。動的登録が必須
- 3 引数版 `registerReceiver` は API 33 で追加。minSdk を 33 に上げて分岐を消した
- **情報のない画面の判定は保存の前に置く。** 後段（`Retention` や解析側）で落とす設計にすると、
  一度ファイルとして書かれてしまい、除外を忘れた解析が黒画像を読んでしまう
- **`StatsStore` のフルスキャンを UI スレッドで走らせない。**
  ファイル数に比例し、実測で 1 件あたり約 0.05ms（10 万件で 5 秒超 = ANR）
- **`TYPE_WINDOW_STATE_CHANGED` のパッケージ名をそのまま前面アプリにしない。**
  通知シェード・ステータスバー・音量バー・ロック画面・キーボードが開いた瞬間にもイベントが
  飛ぶのに、**閉じた時に元アプリのイベントは飛ばない**（元アプリのウィンドウは変わっていない
  ため）。そのまま記録すると `com.android.systemui` に張り付いて二度と戻らない。
  実機 7 日分 25,400 フレームで測ったら **37%（9,483 枚）が誤帰属**していた
  （区間数 871・合計 64 時間・最長 1 区間 348 分。IME も同じ理由で 781 枚）。
  中身を OCR で読むと実際は YouTube や X の画面。判定は `OverlayPackages`
  （unit test あり）。IME は決め打ちにせず `InputMethodManager` から実行時に取る。
  **ランチャーは除外しない** — ホーム画面は実際に前面にあるため。<br>
  残る限界: オーバーレイを経由してアプリを切り替えた場合（最近のアプリ経由など）は
  イベント自体が飛ばないので、**直前のアプリのまま記録される**。修正後も直らない。
  既に書かれた `apps.jsonl` も遡って直らないので、過去データの解析では
  systemui 区間を直前の実アプリで補間する（実装は削除した `scripts/companion-sim.py` の `pkg_eff`。git 履歴の 8dfe14f にある）。

## macOS 版との差分

| 項目 | macOS 版 | Android 版 | 理由 |
|------|---------|-----------|------|
| 撮影間隔 | 5 秒 | 10 秒 | 端末の容量制約 |
| 容量上限 | 40GB / 3 日保持 | 10GB / 14 日保持 | 1 枚が 813KB vs 95.3KB で桁が違う |
| OCR | Apple Vision | ML Kit（日本語・bundled） | macOS は撮影直後、Android は充電中。どちらも並列なし |
| 段階再圧縮 | 廃止 | 廃止 | 縮小しても OCR は速くならず、テキストだけが壊れる |
| 撮影手段 | ScreenCaptureKit | AccessibilityService | Android に相当 API がない |
| 常駐 | メニューバー | AccessibilityService | 通知を持たない分こちらの方が軽い |
| 画面 OFF 中 | 失敗を無視 | 能動的に停止 | スマホは画面 OFF の時間が長い |
| 黒い画面 | そのまま保存 | 保存せず区間だけ記録 | 未移植。Android 側で効果を見てから |
| 自動起動 | `SMAppService` | 不要 | 有効化した時点で永続 |

macOS 版の README は圧縮段を「最大幅」と書いているが、実装は
`kCGImageSourceThumbnailMaxPixelSize`（長辺）なので、Android 版の「長辺」は
macOS 版の**実装**と一致する。

## プライバシー上の性質

macOS 版と同じ扱いだが、スマホは PC より機微な情報が写る頻度が高い。

- 画面全体を 10 秒おきに撮るため、通知・メッセージ・位置情報・決済画面が写り得る
- `FLAG_SECURE` が立っている画面（多くの銀行・決済アプリ）は、**ファイル自体は保存されるが
  中身が黒く塗られる**（Android 16 で実測）。中身は残らないが、アプリ側の宣言に依存するので
  保護の保証にはならない
- 撮影データを外部へ送る処理は持たない。`INTERNET` permission はアプリ自身では `RemoteServer` が
  tailnet 上の PC からの読み取りを受けるためだけに使う（既定はオフ、合鍵が要る）。
  tailnet に他人の端末を入れるなら、合鍵に加えて Tailscale の ACL でこの端末の 8642 番を絞ること
- ML Kit は bundled でも診断データ（端末情報・アプリ情報・インストールごとの ID・性能指標）を
  Google に送る（[ML Kit のデータ開示](https://developers.google.com/ml-kit/android-data-disclosure)）。
  release のマニフェストに `datatransport` の部品が入っていることは確認したが、実際の通信は未計測
- 回収したデータを解析に使う際は、PII を含む前提で扱う
