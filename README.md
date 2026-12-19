# ContextCap

コンテキストしか勝たん。

AI に意図を汲んでもらうには、自分が何を見て、何をしていたかを渡すしかない。
ContextCap は、パソコンとスマホの画面を数秒おきに撮り続け、文字に起こして手元に溜める。
Claude Code はそれを必要な時に読みに行き、溜まった文脈から意図を汲む。

## なぜ撮り続けるのか

- 声を録り続けるのと同じ考え方で、パソコンとスマホの画面も撮り続ける
- iPhone ではそれができない。だからスマホ版は Android で作っている
- 短期的にも役に立つ。Claude Code が時々ここを読みに来て、自分の文脈から意図を汲んでくれる

## Claude Code から読む

パソコンの文字は SQLite に入っていて、全文検索できる（検索語は 3 文字以上）。

```bash
sqlite3 -readonly ~/ContextCap-analysis/ocr.sqlite \
  "select day, base, text from shots
   where status = 'ok' and text_id in (
     select t.id from line_runs r join texts t on t.id between r.first_text and r.last_text
     where r.line_id in (select rowid from lines_fts where lines_fts match '\"検索語\"'))
   order by ts desc limit 20"
```

スマホの文字と画像は、Tailscale 経由で読む。アプリのホームで「パソコンから読む」をオンにすると、
合鍵入りの URL が出る（既定はオフ）。

```bash
curl -H "Authorization: Bearer $TOKEN" http://<スマホの Tailscale アドレス>:8642/2026-10-22/ocr.jsonl
```

画像も 1 枚ずつ取れる。保存形式と手順の詳細は [`CLAUDE.md`](./CLAUDE.md) と各版の README にある。

## 何をして、何をしないか

- 画面全体を撮って保存するだけ。クリック・入力・送信などの操作は一切しない
- **すべてローカルに保存する**。Android 版だけ、tailnet 上の PC から読める読み取り専用の HTTP サーバーを持つ
  （既定はオフ。オンにすると合鍵付きの URL で読める）。Android 版は ML Kit が診断データを
  Google に送る（[ML Kit のデータ開示](https://developers.google.com/ml-kit/android-data-disclosure)。実際の通信は未計測）
- OCR してテキストを確定させてから画像を消す。画像は数日で消えるが、文字は消さずに残す。
  macOS 版は撮影直後、Android 版は充電中にまとめて OCR する
- 解析機能は持たない。溜めたものは Claude Code や別の道具で読む

macOS 版と Android 版があり、**保存ファイルの命名規約が同一**なので、
回収後の解析スクリプトが両方に効く。

| | macOS 版 | Android 版 |
|---|---|---|
| ディレクトリ | [`macos/`](./macos/) | [`android/`](./android/) |
| 撮影間隔 | 5 秒 | 10 秒 |
| 撮影手段 | ScreenCaptureKit | `AccessibilityService.takeScreenshot()` |
| 容量上限 | 40GB（超過分と 3 日超を削除。再圧縮しない） | 10GB（超過分と 14 日超を削除。再圧縮しない） |
| OCR | 撮影直後に Apple Vision | 充電中に ML Kit（日本語・bundled） |
| 常駐 | メニューバー（`LSUIElement`） | AccessibilityService（常駐通知なし） |
| 画面 | メニューバーのポップアップ + 文字の窓（日付・検索） | ホーム + 全画面ビューア + 文字の画面（日付ごと） |
| 画面 OFF 中 | 失敗を無視して次の tick へ | 能動的に停止 |
| 回収 | `~/ContextCap/` を直接 | Tailscale 経由の `curl`、または `adb pull` |
| 技術 | Swift / AppKit / SwiftPM | Kotlin / AGP / Jetpack Compose + Material 3 |

Android 版の UI は Compose だが、**撮影パス（撮る・保存する・再圧縮する・集計する）は
Compose に一切依存しない**。UI を落としても記録は動く。

## 保存形式（両プラットフォーム共通）

```
<root>/YYYY-MM-DD/HHmmss_SSS[.gN].jpg
```

- `gN` は圧縮段。接尾辞がなければ等倍
- **撮影時刻はファイル属性ではなくパスから解釈する。**
  再圧縮でファイルが作り直されても期間集計・古い順判定が壊れないため

| 段 | ファイル名 | 長辺 | quality |
|----|-----------|------|---------|
| gen0 | `HHmmss_SSS.jpg` | 等倍 | 0.75 / 75 |
| g1 | `HHmmss_SSS.g1.jpg` | 1920 | 0.6 / 60 |
| g2 | `HHmmss_SSS.g2.jpg` | 1280 | 0.5 / 50 |
| g3 | `HHmmss_SSS.g3.jpg` | 800 | 0.4 / 40 |

### 段階再圧縮は両プラットフォームで廃止した（2026-08-18）

**もう再圧縮しない。**常に gen0 で撮って OCR し（Android は充電中に）、保持期間を過ぎた
「OCR 済み」画像を削除する。**OCR が済んでいない画像は絶対に消さない。**

保持期間と OCR エンジンだけが非対称:

| | macOS | Android |
|---|---|---|
| OCR | Apple Vision | ML Kit Text Recognition v2（日本語・bundled） |
| 出力 | `~/ContextCap-analysis/ocr.sqlite` | `<day>/ocr.jsonl` |
| 1 枚 | 813KB（3600px） | 95.3KB（1080x2400） |
| 上限 / 保持 | 40GB / 3 日 | 10GB / 14 日 |
| スループット | 1.72 枚/秒（撮影の 8.6 倍） | 7.7 枚/秒（撮影の 77 倍・エミュレータ実測） |

どちらもキューは 2 段（撮影直後を優先、追いつきは暇な時だけ）で、**並列にしない**。

macOS の `ocr.sqlite` は 2026-10-23 から文字を 1 行ずつの辞書で持つ（schema 2）。
同じ画面を 5 秒おきに読むので、486,622 枚の本文 1.54GB のうち種類の違う行は 118MB しかない。
検索索引もこの辞書にだけ張り、ファイルは 6.86GB から 1.00GB になった。検索結果は前と同じ。
`shots` は前と同じ列を返すビューとして残している。詳細は `macos/README.md` の「文字は 1 行ずつの辞書で持つ」。

2026-10-30 から、macOS は OCR の行を画面の境目（分割ペインの境目・タブバー・枠線）で割り、
領域ごとに並べて空行で区切ってから保存する。分割画面で左右のペインの行が交互に並ばない。
詳細は `macos/README.md` の「分割画面の境目で行を割る」。Android は変えていない。

廃止した理由は、同一画像の統制実験（60 枚・`lines` 分位で層化）で
**再圧縮に実害しか無いと分かった**から。

| 段 | 平均行数 | 文字保持 | 行近似一致(≥0.85) | 平均 OCR ms | 1 枚 |
|----|---------|---------|------------------|-----------|------|
| gen0 | 101.0 | 1.000 | 1.000 | 592 | 813KB |
| g1 | 97.3 | 0.948 | 0.751 | 575 | 278KB |
| g2 | 88.5 | 0.891 | 0.568 | 547 | 106KB |
| g3 | 24.1 | 0.258 | 0.056 | 327 | 40KB |

- **縮小しても OCR は速くならない。**時間は解像度ではなく行数に比例する（≒ 5.5ms/行 + 60ms）。
  g3 だけ速いのは行数が 1/4 に落ちている＝読めていないから
- 適応撮影プロファイル（`CaptureGeneration`）も廃止。一度 g1 が採用されると
  新規撮影まで 1920/q60 に落ち、実際 gen0 が 1 枚も撮られない状態が続いていた
- この順序ミスで、2026-08-18 時点の corpus の 39%（20,007 枚）が圧縮後の画像で
  OCR され、未 OCR の 4,068 枚は gen0 が 1 枚も残っていなかった

`.gN` 接尾辞の**パースは残す**。既存アーカイブに `.g1` が 24,148 枚あり、
読めないと撮影時刻の解釈と OCR の同一性判定が壊れる。

保存形式そのもの（パス規約・時刻の読み方）は Swift と Kotlin に別々に実装されている。
**片方だけ変えると解析側が壊れる。**

## Android 版だけにあるもの

スマホは「どのアプリを見ていたか」がそのまま文脈になるので、Android 版だけ前面アプリを記録する。

```
<root>/YYYY-MM-DD/apps.jsonl
```

- 前面アプリが**切り替わった瞬間だけ** 1 行（`{"t":"HHmmss_SSS","pkg":...,"label":...}`）。
  撮影のたびに書くと 1 日 8,000 行を超えるが、変化点だけなら 1 日数十行で収まる
- 解析側は「この時刻以降はこのアプリ」と読む。最初の記録より前の画像は所属不明

この索引の上に、アプリ別の枚数・容量集計、アプリ単位の一括削除、アプリ単位の撮影除外、
名前での絞り込みが乗っている。画像 1 枚単位の削除はビューアから行う。
撮影を止めたアプリは一覧の先頭に別グループで固定し、**画像が 0 枚でも行を消さない**
（消すと一覧から辿れなくなり、解除できなくなる）。

もう 1 つ、**情報のない画面は保存しない**（これは macOS 版も同じ）。DRM 保護（`FLAG_SECURE`）の画面と
AOD は撮れても中身が真っ黒なので、画像は捨てて区間だけを `blackouts.jsonl` に残す。

```
<root>/YYYY-MM-DD/blackouts.jsonl
{"t":"213040_120","state":"start"}
```

2 時間の映画なら 720 枚の黒い JPEG が 2 行になる。黒でも `apps.jsonl` には残すので、
「Netflix を 2 時間見ていた、画面は取れていない」までは復元できる。

ContextCap 自身の画面も撮る。止めたければ他のアプリと同じく「アプリ別」から除外指定する。

macOS 版に `apps.jsonl` 相当はない。

## アイコン

図柄は撮影枠の中で、画面が行にほどける形。上の塊が撮った画面、下の 3 本が残る文字を表す。
形は `scripts/make-icons.py` の 1 か所だけで定義している。このスクリプトが
`assets/icon.svg`、メニューバー用の `assets/menubar.svg`、Android のベクタ、LP のアイコンを書き出す。
macOS の `.icns` とメニューバーの PNG は、`build-app.sh` がビルドのたびに SVG から作る。

## セットアップ

- macOS: [`macos/README.md`](./macos/README.md)
- Android: [`android/README.md`](./android/README.md)

実装・検証の作法は [`CLAUDE.md`](./CLAUDE.md)。

## エージェントから読む（macOS）

`scripts/contextcap-mcp.py` は `ocr.sqlite` を読むだけの MCP サーバー（stdio）。
エージェントが SQL を書かずに、語での検索・期間の一覧・記録の状態を引ける。書き込みの口は無い。

```bash
claude mcp add contextcap -- /path/to/contextcap/scripts/contextcap-mcp.py
```

| ツール | 返すもの |
|---|---|
| `contextcap_search` | 語を含む行を 10 分ごとの窓にまとめ、当たった語の多い窓・新しい窓から。窓ごとに当たった行だけ |
| `contextcap_timeline` | 期間内の文字を 10 分ごとに。窓の中で同じ行は 1 回だけ |
| `contextcap_status` | 記録の範囲、最新の OCR 済みフレームの時刻、直近 1 時間の件数 |

`"..."` で囲んだ句が 1 件も当たらなければ、前半と後半に割って引き直す（OCR の 1 文字誤読を拾う）。
ベクトル検索は入れていない。比べた結果と理由は
[`docs/results/2026-10-23-search-eval.md`](./docs/results/2026-10-23-search-eval.md)。
Android の文字は対象外で、端末の `RemoteServer` から読む。

## 文字の DB を Google Drive にバックアップする（macOS）

`scripts/contextcap-backup.py` は、`ocr.sqlite` の写しを 1 日 1 回 Google Drive に送る。
手元の DB はそのまま残す。画像、`keys.jsonl`、`gaps.jsonl`、Android の記録は送らない。アプリには入っていない。

1 回の流れは次のとおり。

1. `sqlite3 -readonly` で開き、`VACUUM INTO` で一時ディレクトリに写す。元の DB には書かない
2. 写しに `PRAGMA integrity_check` をかけ、`ok` でなければ止める
3. zstd（レベル 3）で圧縮し、gog で Drive のフォルダに送る
4. Drive 側の md5 と大きさを手元と比べ、合ったときだけ次へ進む
5. 古い世代をゴミ箱に移す。日ごとに最新の 1 つを、新しい日から 7 日分残す

`cp` でそのまま写さないのは、アプリが 5 秒おきに書いているため。
sqlite3 の `.backup` は 100 頁ごとに読み直し、途中で書き込みがあると最初からやり直す。
`VACUUM INTO` は 1 つの読み取りトランザクションで写すので、写しは 1 時点の状態になる。

`ocr.sqlite-wal` と `-shm` が無いと、readonly では開けず、その回は直らないエラーで失敗する。このときファイルは作らない。
macOS の SQLite は書き手が閉じた後もこの 2 つを残すので、ふだんは起きない（2026-12-19 に合成の DB で確かめた）。

消すのは、このスクリプトが送ったときに状態ファイルの台帳に書いた fileId のファイルだけ。
Drive 側の場所、名前、md5 のどれかが台帳と違えば消さない。台帳を失っても古い世代が残るだけで済む。
ゴミ箱に移したファイルは Drive が 30 日後に消す。それまでは容量に数えられる。

送る前に毎回次の 3 つを見て、当てはまれば送らずに止める。

- gog が返したアカウントが設定と違う
- Drive の空きが、圧縮後の大きさの 7 世代分に足りない
- 送り先のフォルダに owner 以外の権限がある（共有されている）

### 入れ方

前提は gog（Drive の権限まで取ったアカウント）、zstd、uv。

```bash
gog -a you@example.com drive mkdir ContextCap-backup --json     # 返ったフォルダ ID を控える
mkdir -p ~/.config/contextcap
cp scripts/contextcap-backup.env.example ~/.config/contextcap/backup.env
chmod 600 ~/.config/contextcap/backup.env                       # GOG_ACCOUNT と DRIVE_FOLDER_ID を書く
./scripts/contextcap-backup.py install                          # 毎日 10:30。--hour と --minute で変えられる
launchctl kickstart -k gui/$(id -u)/app.imichat.contextcap.backup   # 今すぐ 1 回
./scripts/contextcap-backup.py status
```

`install` は次の 3 つを行う。

- 本体を `~/.local/share/contextcap-backup/` に写す。別の LaunchAgent（asc-analytics）で、launchd から `~/Documents` の下を TCC で読めなかったため。このリポジトリでは試していない
- `~/Library/LaunchAgents/app.imichat.contextcap.backup.plist` を書き、`launchctl bootstrap` で読み込ませる
- 自分で無効にした状態と、失敗の日数を消す

リポジトリの本体を直したら、`install` をもう一度走らせて写し直す。

plist は `StartCalendarInterval` で回す。寝ていた間に過ぎた分は、起きたときに 1 回走る。
電源を切っていた間の分は走らない。実行中は `caffeinate -i` でアイドルスリープを止める。
gog は Keychain から鍵を読むので、端末で通っても launchd で通るとは限らない。入れたら `kickstart` で 1 回確かめる。

| 置き場 | 中身 |
|---|---|
| `~/.config/contextcap/backup.env` | 設定。リポジトリには例（`scripts/contextcap-backup.env.example`）だけを置く |
| `~/.local/state/contextcap-backup/state.json` | 台帳、失敗の回数、最後のエラー、前回の計測値 |
| `~/.local/state/contextcap-backup/tmp/` | 1 回分の一時ファイル。終わったら消す。前の回が残した分は次の回が消す |
| `~/Library/Logs/contextcap-backup/` | ログ。1MB で回し、3 つまで残す |

Drive の世代の名前は `ocr-YYYYMMDD-HHMMSS.sqlite.zst`（現地時刻）。

### 止め方

```bash
launchctl bootout gui/$(id -u)/app.imichat.contextcap.backup    # 次のログインまで止める
./scripts/contextcap-backup.py uninstall                        # plist も消す。Drive の世代、設定、台帳は残す
```

### 戻し方

```bash
./scripts/contextcap-backup.py verify                           # 最新の世代を読み戻して確かめ、一時ファイルは消す
./scripts/contextcap-backup.py restore --out ~/ocr-restored.sqlite   # 最新の世代を展開して置く。--id で世代を選べる
```

`verify` と `restore` は、md5 が台帳と合うか、`PRAGMA integrity_check` が `ok` か、`frames` の件数が台帳と合うかを JSON で出す。
`restore` は元の DB の場所には書かない。入れ替えるときは ContextCap を終了し、
`~/ContextCap-analysis/` の `ocr.sqlite` と `-wal`、`-shm` を退けてから、展開したファイルを `ocr.sqlite` として置く。
台帳の無い Mac では、Drive のフォルダで名前が一番新しい世代を使う。

### 失敗したとき

| 種類 | 例 | 扱い |
|---|---|---|
| 一時的 | gog の終了コード 7、8。接続の失敗、名前解決の失敗、5xx | 30 秒、2 分、8 分の間を空けて 3 回まで再試行する |
| 直らない | 認証切れ（4）、404（5）、権限（6）、設定の誤り、Drive の空き不足、フォルダの共有 | 再試行せずにその回を止め、Discord に知らせる（1 日 1 回まで） |

gog の終了コードは `gog schema` の表と、2026-12-19 に存在しない ID などで叩いて確かめた値。
名前解決の失敗を一時的とみなすのは、スリープから起きた直後、ネットワークが戻る前に起動されることがあるため。
表にない終了コード 1 は直らない側に数える。

失敗が 3 日続くと、Discord に知らせ、`launchctl disable` と `bootout` で自分を止める。
日で数えるので、同じ日に何度失敗しても 1 日になる。直したら `install` で入れ直すと、無効の状態と失敗の日数が消える。
Discord への送信は `~/.agents/skills/discord-webhook/scripts/send_discord.py` を使う。無い Mac ではログに残すだけになる。

設定ファイルが読めないときも、直らないエラーとして数える。
uv や Python が起動しない、plist の引数が読めないといった、スクリプトが動き出す前の失敗は数えられない。
そうした失敗は `~/Library/Logs/contextcap-backup/<ラベル>.launchd.log` に残るだけになる。

試験は `uv run --with pytest pytest tests/backup -q`。世代の選び方、台帳にないファイルを消さないこと、終了コードの分け方、再試行、失敗の日数と自己無効化を見る。

### 実測（2026-12-19、launchd から 1 回）

| 項目 | 値 |
|---|---|
| 写し（`VACUUM INTO`） | 45.6 秒、2,775,130,112 バイト |
| 写しの `integrity_check` | 88.7 秒 |
| zstd -3 と `zstd -t` | 11.8 秒、994,463,305 バイト（元の 36%） |
| 送信 | 694.7 秒（約 1.4MB/秒） |
| 1 回の合計 | 847.4 秒 |
| `verify`（読み戻し、展開、`integrity_check`） | 183.6 秒 |

plist の `LowPriorityIO` と `Nice` 10 の下で測った値。同じ日に端末から手で測ったときは、写しが 25 秒、`integrity_check` が 56 秒、zstd -3 が 2 秒だった（各 1 回）。
zstd -9 は 19 秒で 920,954,536 バイトだった（1 回）。送信が 1 回の時間のほとんどを占める。

## スクリーンタイムと就寝・起床（解析スクリプト）

`scripts/screentime.py` は、スマホと PC の記録を合わせて、日ごとの使用時間と就寝・起床の時刻を推定する。
アプリには入っていない。読むだけで、記録には書き込まない。

```bash
./scripts/screentime.py                          # 既定の入力を全部読む
./scripts/screentime.py --since 2026-10-01 --idle 180
./scripts/screentime.py --warnings all           # 警告を省略せずに出す
./scripts/screentime-check.py                    # 合成データでの検算（実データは使わない）
```

読む入力は次のとおり。

| 機器 | 操作とみなすもの | 画面ON（上限） |
|---|---|---|
| スマホ | 前面アプリの切り替え（`apps.jsonl`） | 撮影できた時刻（`ocr.jsonl`） |
| PC | キー入力（`~/ContextCap/<day>/keys.jsonl`、2026-09-30 から）。無い日は撮影時刻で代用 | 撮影できた時刻（`ocr.sqlite` の `frames`） |

スマホは `~/ContextCap-analysis/android-device/` と `android-backup-*/ContextCap/` を全部読み、
同じ日が重なれば (日, 時刻) で重複を除く。`--android` で読むフォルダを指定できる。

数え方は次のとおり。

- 操作の後 `--idle` 秒までを使用中とみなし、画面ONの区間で切って足す
- 合成はスマホと PC の和集合で、同時に使っていた時間は 1 回だけ数える。片方の記録が無い日は出さない
- 睡眠は、両機器の操作を日付で切らずに 1 本の時間軸に並べて探す。その日に終わる一番長い空白を採る
- 目覚ましで時計アプリが前に出た行と、その直後の 1 行は操作に数えない。
  鳴って約 10 分で自動で止まり、元の画面に戻った行も記録されるため
- `--idle` 秒の中に 1 回しかない操作は、睡眠の空白を区切らない（夜中に時刻を見た、など）。`--count-lone` で区切る
- キー記録の前の日の PC は撮影時刻で代用するが、睡眠の判定には使わない。
  画面ロックをかけずに夜通し撮れていた日があるため

既定値の `--idle 300`、`--min-sleep 3`、単発の操作を区切らない規則は仮置きで、本人が決めた値ではない。
`--idle` を変えるとスマホの使用時間が大きく変わる。スマホの操作はアプリの切り替えしか取れていないので、
同じアプリの中でスクロールし続けた時間は `--idle` 秒しか数えない。

想定外のものは捨てずに、表の印と末尾の警告に出す。

- 睡眠の `(画面ON)` は、空白の中でスマホの画面が点いていた時間。自動再生の動画や放置ゲームで画面が点いたままの夜がある。
  見ていたのか寝ていたのかは、いまの記録では区別できない
- 画面ONのまま操作が `--long-idle` 分以上ない区間（例: ランチャーのまま数時間）
- 記録が欠けた日にかかる空白（`不明`・`片方のみ`）、短すぎる空白、長すぎる空白、15 時以降に終わる空白

出力の形（値は架空）:

```
日付             就寝    起床  睡眠  (画面ON)  スマホ操作  (画面ON)    PC操作  (画面ON)  合成操作  (画面ON)
2026-01-02  前日23:40   07:55  8:15      0:10        5:00     11:00      6:00      8:00     10:00     16:00
2026-01-03      02:10  06:30*  4:20      2:00        6:00     12:00      7:00      9:00     11:00     17:00
```

触った信号を足すときは、`load_android` と `load_mac` が返す `Device.events`（操作した時刻の列）に足す。
集計と睡眠の判定は `events` と `on`（画面ONの区間）しか見ない。

## 設計文書

- [`docs/android-design.md`](./docs/android-design.md) — Android 版の設計と、
  なぜ MediaProjection ではなく AccessibilityService を使うのか
- [`docs/android-ui-design.md`](./docs/android-ui-design.md) — Android 版の画面設計
  （設定画面ではなく観測ダッシュボードとして組む、という判断）

## プライバシー上の性質

画面全体を数秒おきに撮るため、通知・メッセージ・決済画面などが写り得る。
撮影データを外部へ送る処理はどちらの版も持たないので、データは手で回収するまで端末内に留まる。
Android 版は `INTERNET` permission を宣言している。アプリ自身の使い道は、tailnet のアドレスでだけ
待ち受ける読み取り専用サーバー（`RemoteServer`）だけで、既定はオフ、合鍵が無いと読めない。
書き込み・削除の口は無い。ML Kit の診断データ送信はこれとは別にある（上記）。

回収したデータを解析に使う際は、PII を含む前提で扱うこと。
`apps.jsonl` は画像そのものではないが、利用アプリの遷移という別種の機微情報になる。

どちらの版も、保護された領域は**黒く塗られた状態で撮影される**（撮影自体は止まらない）。

- macOS 版は DRM 保護コンテンツの領域が黒くなり、**そのままファイルとして保存される**
- Android 版は `FLAG_SECURE` のウィンドウが黒くなる（Android 16 で実測）。
  全面が黒ければ保存せず区間だけ残すが、**部分的に黒い画面はそのまま保存される**
- どちらもアプリ側の宣言に依存するので、保護の保証にはならない

**全面が黒いフレームは、どちらの版も保存せずに捨てる。** 判定は保存の前に置いてある
（後段で落とすと、黒画面を annotator が誤読して閉ループを作った件と同型の罠になる）。ただし**部分的に黒い画面は残る**ので、解析に回すときは除外すること。

判定は「黒いピクセルの割合」ではなく格子のセル単位で行う。真っ黒地に白文字のダークモード画面は
9 割以上のピクセルが黒く、割合だけでは保護画面と区別が付かないため。

## 観測できなかった区間のログ

画像を保存しなかった区間も、**その事実だけは JSONL に残す**。変化点方式で、状態が変わった
瞬間だけ 1 行書く。日付をまたいで継続していたら翌日のファイルの先頭にも書き直すので、
日ごとのファイルだけ見れば区間が復元できる。

| ファイル | 対象 | macOS | Android |
|---|---|---|---|
| `blackouts.jsonl` | 全面が黒くて捨てたフレームの区間 | ✅ | ✅ |
| `gaps.jsonl` | **撮影が途切れた理由**（スリープ／消灯／ロック／撮影失敗／アプリ起動・終了） | ✅ | — |
| `apps.jsonl` | 前面アプリが切り替わった時刻 | — | ✅ |
| `keys.jsonl` | キー押下と使用ショートカット（前面アプリ付き・押下のみ・保持無期限） | ✅ | — |

```
<root>/YYYY-MM-DD/blackouts.jsonl   {"t":"HHmmss_SSS","state":"start"|"end"}
<root>/YYYY-MM-DD/gaps.jsonl        {"t":"HHmmss_SSS","state":"sleep","reason":"..."}
<root>/YYYY-MM-DD/keys.jsonl        {"t":"HHmmss_SSS","key":"c","mods":["cmd"],"app":"com.google.Chrome"}
```

`keys.jsonl` は macOS 版のみ。要アクセシビリティ権限で、詳細は `macos/README.md`。

`gaps.jsonl` が無いと、スクショが無い時間について「PC の前にいなかった」のか
「スリープしていた」のか「ロック中で撮影が失敗していた」のかを解析側で区別できない。
`state` は `app_start` / `app_stop` / `sleep` / `wake` / `screens_off` / `screens_on` /
`locked` / `unlocked` / `capture_failed` / `capture_ok`。`reason` は任意。
