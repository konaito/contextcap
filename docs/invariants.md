# 暗黙の不変条件

コードが黙って前提にしている条件を並べ、1 件ずつ成り立つ証拠か破れる反例を付けた一覧。
調べたのは 2026-12-05 の `main`（8c2f5b7）。反例は直していない。

## 結果の区分

| 区分 | 意味 |
|---|---|
| 証明 | z3 で、手で写したモデルについて否定が unsat になった。コードそのものの証明ではないので、同じ性質を実コードの試験でも確かめた |
| 全数 | 実コードを、関係する入力の全部で走らせた |
| 試験 | 実コードに対する property test（生成と縮小つき）。回数は各行に書く |
| 実データ | `~/ContextCap-analysis/ocr.sqlite` などを読むだけで数えた。件数は 2026-12-05 時点 |
| 反例 | 破れる入力を見つけた。再現の試験かクエリを添える |
| 未確認 | 確かめる手段を持っていない |

「契約の外」は、撮影の経路では作られない入力で破れるもの。実害の見込みは各行に書く。

## 道具

| 用途 | 選んだもの | ライセンス・版 | 比べた候補と外した理由 |
|---|---|---|---|
| Kotlin の property test | kotest-property | Apache-2.0、6.2.7（2026-11） | jqwik 1.10.2 は JUnit Platform のエンジンで、既存の JUnit4 の試験 13 クラスの走らせ方を変える必要がある。kotest-property は JUnit4 のまま `runBlocking { checkAll(...) }` で呼べる |
| Swift の property test | swift-property-based（x-sheep） | MIT、2.1.0 | 同時に進めている cc-bugprop の選定（`macos/Package.swift` の testTarget `ContextCapTests`）にそろえた |
| Python の property test | hypothesis | MPL-2.0、6.170 | `uv run --with` で入る |
| 証明 | z3-solver | MIT、4.15.4 | `uv run --script` で入る。lean と kani は手元にあるが、Swift と Kotlin のコードには直接使えない。Dafny は入っていない |

## 走らせ方

```bash
cd android && ./gradlew :app:testDebugUnitTest --tests "*Invariant*"   # Kotlin（Invariant*Test）
cd macos && swift test --filter Invariant                               # Swift（Tests/ContextCapTests/Invariant*）
uv run --script scripts/invariants/proofs.py                            # z3
uv run --with pytest --with hypothesis --with "mcp>=2.3,<3" pytest -q scripts/invariants/test_mcp_readonly.py
scripts/invariants/check-data.py          # 実データ。読むだけ。ocr.sqlite の分は約 10 分かかる
```

素通りの試験になっていないことを、製品のコードを一時的に壊して確かめた（確かめた後に戻した）。
`OCRStore` の範囲を延ばす条件を外すと D1 が落ち、`GapLog` の重複の検査を外すと L4 が落ち、
`Retention.kt` の並びを新しい順にすると R2・R3 が落ちた。
分岐に届いているかは、試験の中で数えて 0 でないことを確かめている（S3 の 200、B2 の反転、L1 の先頭の end、L4 の書き直し）。

## 範囲の外

過去に直した不具合の再発防止は cc-bugprop（`chore/bug-property-tests`）の範囲なので、ここでは試験を書いていない。
撮影時刻を属性ではなくパスから読む件、`.gN` 接尾辞、OverlayPackages の誤帰属、FrameBlackness のダークモード、
failed と壊れた行を削除の判断に使わない件、同じ端末からの接続を 403 にする件がこれに当たる。

## F 保存形式

| ID | 場所 | 条件 | 確かめ方 | 結果 |
|---|---|---|---|---|
| F1 | `CaptureFile`（両方） | 名前から撮影時刻へ戻すと元の時刻（ミリ秒）になる | 試験 5,000 回（Asia/Tokyo、2020〜2040 年） | 夏時間の無い TZ では成立。**反例**: 夏時間の終わり |
| F2 | `StatsStore.rescan`、`AppUsageIndex`、`CaptureBrowser` | 名前の文字列順が撮影時刻の順 | 試験 5,000 組（Asia/Tokyo） | 夏時間の無い TZ では成立。**反例**: 夏時間の終わり |
| F3 | `CaptureFile.captureDate(Of)` の文書 | 規約外の名前なら nil / null | 試験 5,000 回（規約どおりの名前は往復する） | **反例**: `2026-1-5/120000_000.jpg` を受け付ける（両方） |
| F4 | `StatsStore.rescan` | 最古・最新が全画像の撮影時刻の最小・最大 | 試験 300 回（Asia/Tokyo） | 夏時間の無い TZ では成立。**反例**: 夏時間の終わり |
| F5 | 実ファイル | 日付ディレクトリと画像の名前が規約どおり | 実データ: Mac 30,337 枚、Android の回収分 43,586 枚 | 成立 |
| F6 | `frames` | `day`・`base`・`gen`・`ts` が `path` の名前と一致する（`ts` は Asia/Tokyo で読む） | 実データ 823,988 行 | 成立 |

F1・F2・F4 の反例は `InvariantCaptureFileTest` と `InvariantLogsTest` にある。
America/New_York の 2026-11-01 01:30 EDT と 01:30 EST は同じパスになる。
後の撮影が先の撮影のファイルを上書きし、名前からは EST 側の時刻しか戻らない。
文字列順では 01:30 EDT の撮影が 01:25 EST の撮影より後になる。
StatsStore は文字列順で最古を選ぶので、01:50 EDT と 01:20 EST の 2 枚があると後の撮影を最古と出す。
本人の端末は Asia/Tokyo で夏時間が無い。配布版を夏時間のある地域で使う人と、旅行で TZ が変わったときに当たる。
TZ が変わった場合は試していない（未確認）。

F3 は撮影の経路では起きない。アプリは `dayDirName` と `timeStem` で 2 桁・3 桁にそろえた名前しか作らないため。

## D ocr.sqlite（schema 2）

| ID | 条件 | 確かめ方 | 結果 |
|---|---|---|---|
| D1 | 範囲 `line_runs(l, a, b)` の中のどの本文 `t`（a ≤ t ≤ b）も、行 `l` を含む（検索の `BETWEEN` の前提） | 試験 150 回（本文の列を insert）。実データ: 範囲 2 万件を無作為抽出、中の本文 84,122 件は全部 | 成立 |
| D2 | 本文のどの行も、ちょうど 1 つの範囲に入る | 試験 150 回。実データ: Σ(範囲の長さ) = Σ(本文ごとの相異なる行数) = 60,631,059（D1 と D3 と合わせて同値） | 成立 |
| D3 | 範囲は first ≤ last で、同じ行の範囲は重ならない | 試験 150 回。実データ 15,189,749 範囲 | 成立 |
| D4 | `lines.text` と `texts.line_ids` に重複が無い。`texts.id` は 1 から隙間なく連番。行は改行を含まない | 試験 150 回。実データ（lines 5,323,190、texts 584,997） | 成立。**反例（契約の外）**: NUL を含む行 |
| D5 | `shots.text` は書いた本文を返す。`text_id` が NULL ⇔ 本文が空。ok なら text_id あり、ok 以外は NULL、empty は lines = 0 | 試験 150 回。実データ 823,988 行 | 成立 |
| D6 | 3 文字以上の語の検索は、行を大文字小文字を無視して部分一致で探した結果と同じ | 試験 150 回 × 7 語。実データ: 実在の行から切り出した 40 語 × 全行 | 成立。2 文字以下とは大文字小文字の扱いが違う（下） |
| D7 | `lines.key`・`texts.key` は本文の SHA-256 の先頭 8 バイトを big-endian の符号付き整数にした値（Swift と `ocr-compact.py` で同じ） | 証明（畳み込み = 8 バイトの連結）。実データ: lines 全行、texts 2 万件を無作為抽出 | 成立 |
| D8 | 参照が切れていない（frames → texts、texts の各要素 → lines、line_runs → lines と texts の id の範囲、lines_fts の文書数 = lines） | 実データ（要素 70,761,145 個） | 成立 |
| D9 | `frames.lines` = 本文の空でない行の数（空行はまとまりの区切り） | 試験（Y2）。実データ: ok の 787,493 行 | 成立 |
| D10 | `PRAGMA quick_check` | 実データ | 成立 |

D1 は帰納法でも言える。`internText` が新しい本文に `id = max + 1` を振り、その本文に含まれる行 `l` についてだけ、
`last_text = id - 1` で終わる最新の範囲を `id` まで延ばすか、`(l, id, id)` を足す。
延ばす範囲は直前の本文 `id - 1` まで `l` を含んでいた（帰納の仮定）ので、延ばした後も範囲の中はすべて `l` を含む。
本文は消さず、書き込みは `BEGIN IMMEDIATE` で 1 本ずつなので、連番は崩れない（D4 の実データとも一致）。
この議論は「書き手が `internText` か `ocr-compact.py` の 2 つだけ」を前提にしている。

D4 の反例は `InvariantOCRStoreTests.nulInLineBreaksDictionaryUniqueness`。
`sqlite3_bind_text` に長さ -1 を渡しているので、`a<NUL>b` は `a` として入り、key は `a<NUL>b` で計算される。
その後に `a` を書くと key が違うので別の行になり、`lines` に同じ text の行が 2 つできる。本文も往復しない。
Vision の出力に NUL は出ないので、撮影の経路では起きない。

D6 の補足は `shortAndLongQueriesFoldCaseDifferently`。3 文字以上は FTS5 の trigram（大文字小文字を区別しない）、
2 文字以下は `instr`（区別する）で引く。`ABC` だけの画面は `abc` では当たり、`ab` では当たらない。
仕様か偶然かは判断していない。

## R Retention

| ID | 場所 | 条件 | 確かめ方 | 結果 |
|---|---|---|---|---|
| R1 | `Retention.kt` | 消すのは文字が確定した画像だけ | 試験 400 回 | 成立 |
| R2 | `Retention.kt` | sweep の後、文字が確定した画像が残っているなら、それらは保持期間内で、合計は上限以下（超えていたときは上限の 90% 以下） | 試験 400 回 | 成立 |
| R3 | `Retention.kt` | 残った確定済みの画像は、消した画像より古くない（古い順に消す） | 試験 400 回 | 成立 |
| R4 | `Retention.kt` | jpg 以外（apps.jsonl など）は消さない。結果の枚数とバイト数は実際に消した分と一致する | 試験 400 回 | 成立 |
| R5 | `Retention.kt` | 下げる先 `budget / 10 * 9` は 0 以上で上限以下。Long を超えない | 証明（0 ≤ budget ≤ Long.MAX）。試験 10,000 回 | 成立 |
| R6 | `Retention`（両方） | 「保持期間外でも上限超過でもない最初の 1 枚」で break しても、最後まで見たときと消す集合が同じ | 証明（8 枚まで、時刻・大きさ・確定済みかは任意）。並べ替えの前提を外すと反例が出ることも確かめた | 成立 |

macOS の `Retention.swift` は同じ形のコードを読んで R6 のモデルに当てはまることを見ただけで、R1〜R4 の試験は Kotlin 側だけ。

## O ocr.jsonl（Android）

| ID | 場所 | 条件 | 確かめ方 | 結果 |
|---|---|---|---|---|
| O1 | `OcrLog.append` / `parseLine` | 書いた 1 件はファイルを通しても同じ値に戻り、1 件 1 行になる | 試験 3,000 回（制御文字、引用符、改行、かな） | 成立。**反例（契約の外）**: 対になっていないサロゲートは `?` になる |
| O2 | `textSecuredStems` / `indexedStems` | 書き込みが途中で切れても、削除してよいと判断した stem は「読んだ」stem に含まれる | 試験 1,000 回（切れる位置は任意）。実データ: Android の回収分 438,797 行 | 規約どおりの stem では成立。**反例（実害なし）**: 形式外の文字列が入る |
| O3 | `textSecuredStems` | 削除してよいのは、その stem 自身の行が status まで書けた画像だけ | 試験（下の入力） | **反例** |

O3 の反例は `InvariantOcrLogTest` の `O3 の反例`。
`{"t":"120000_000",…,"bytes":95` まで書いて落ちた行の後ろに、次の 1 件が改行なしで続くと、
`parseFlatObject` は数値の欄を `,` まで読むので、2 行が 1 件として読める。
その結果、120000_000 に次の行の status（ok）と本文が付き、Retention は 120000_000 の画像を消せる。
120000_000 の本文は記録されていないので、その画面の文字は残らない。
起きるのは、追記の途中でプロセスが落ちたかディスクが一杯になったときに限られる。実データの壊れた行は 4 行で、この形かは見ていない。

O2 の反例は `{"t":` まで書いて落ちた場合で、`{"t":"120010_000"` が確定済みの集合に入る。
どの画像の名前とも一致しないので、消える画像は増えない。

## S RemoteServer と合鍵（Android）

| ID | 場所 | 条件 | 確かめ方 | 結果 |
|---|---|---|---|---|
| S1 | `RemoteServer.resolve` | 返すのは root の下（canonical）の、`.tmp` でないものだけ | 試験 5,000 回（`..`、`%2e`、root の外を指すリンクを混ぜる） | 成立 |
| S2 | `RemoteServer` | どんな要求でも端末の木（ファイルの中身とリンク）は変わらない | 試験 300 要求（PUT・DELETE・MOVE などを含む）。grep: RemoteServer.kt にファイルを書く API が無い | 成立 |
| S3 | `RemoteServer` | 正しい合鍵が無い要求に 200 を返さない。200 は GET と HEAD だけ | 試験 300 要求（200 に届いた回数が 0 でないことも確かめる） | 成立 |
| S4 | `RemoteAccess.newToken` | 合鍵は 43 文字の base64url で、URL にそのまま載る | 試験 2,000 回 | 成立 |
| S5 | `TailnetAddress` | 拾う IPv4 は 100.64.0.0/10 だけ | 証明（ビット演算 ⇔ 範囲）。全数（先頭 2 オクテットの 65,536 通り） | 成立 |
| S6 | `TailnetAddress.pick` | 返すのは Tailscale の IPv6（fd7a:115c:a1e0::/48）を持つインターフェースの、100.64.0.0/10 の IPv4。候補があれば null にしない | 試験 5,000 回 | 成立 |
| S7 | `RemoteServer.authorized` | 合鍵の比較にかかる時間が、一致した文字数で変わらない | `MessageDigest.isEqual` を使っていることを読んだだけ | 未確認 |

## B FrameBlackness

| ID | 条件 | 確かめ方 | 結果 |
|---|---|---|---|
| B1 | 輝度は 0〜255 で、途中の値は Int を超えない。1 画素の画面は輝度 16 以下のときだけ情報なし | 証明。全数（Kotlin、2^24 色 × alpha 4 通り） | 成立 |
| B2 | 画素を暗くしても「情報なし」は「情報あり」に変わらない | 試験 2,000 回。輝度の単調性は証明 | 成立 |
| B3 | 大きさが合わない入力では例外を出さず false | 試験 2,000 回（小さい大きさ） | **反例**: width × height が Int を超えると検査をすり抜ける |
| B4 | Swift と Kotlin の判定が同じ | コードを読み比べただけ | 未確認 |

B3 の反例は Kotlin が `isUninformative(IntArray(0), 65536, 65536)` で ArrayIndexOutOfBoundsException。
Swift は `width: 1 << 32, height: 1 << 32` の掛け算でトラップしてプロセスが落ちる（`blacknessTrapsOnOverflowingSize`）。
呼び出し側は 160px 以下に縮めてから渡し、その範囲では桁あふれしないことを証明した（B3'）。撮影の経路では起きない。

## L 変化点のログ

| ID | 場所 | 条件 | 確かめ方 | 結果 |
|---|---|---|---|---|
| L1 | `BlackoutLog`（両方） | 1 日のファイルの中で start と end が交互 | 試験（Kotlin 500 回、Swift 300 回）。実データ: Mac 84 日 395 行は成立 | 1 つのプロセスの中では成立。**反例（実データ）**: Android の回収分で start が 2 行続く所が 32 か所 |
| L3 | `AppUsageIndex.packageAt` | その時刻以前で最も新しい記録のパッケージ。同じ時刻は後に書いた方 | 試験 3,000 回 | 成立 |
| L4 | `GapLog` | 1 つのプロセスの中で、異常状態とそれを解く状態が交互（日をまたいだ書き直しを除く） | 試験 300 回。実データ: 108 日 6,644 行 | **反例（実データ、原因未確認）**: 2026-10-22 に screens_off が解かれずに 2 回 |
| L5 | `GapLog` の文書 | 日ごとのファイルだけ見れば区間が復元できる | 試験（下の入力）。実データ | **反例** |
| L6 | `apps.jsonl`（Android） | 追記の順に `t` が増える | 実データ: 43,014 行 | 成立（AppUsageIndex は並べ直すので必須ではない） |

L1 の実データの反例は start, start の形だけで、end, end は無い。
黒のまま日をまたいで抜けると、翌日のファイルは end で始まる（試験と、実データの Mac で 3 日）。
これはコードの文書どおりで、破れではない。
`BlackoutLog` の状態はメモリにしか無く、サービスが作り直されると黒の区間の end を書かないまま start を書く。
これで説明がつくが、作り直しが起きた時刻の記録が無いので原因は確かめていない。

L4 の実データは、05:15 の screens_off の後、screens_on が無いまま 14:59 にもう一度 screens_off がある。
間に app_start は無い。`GapLog.record` は状態を先に進めてから書き、書き込みの失敗を見ない
（`BlackoutLog` は成功したときだけ状態を進める）。screens_on の書き込みが失敗すればこの形になるが、確かめていない。

L5 の反例は `gapDayFileIsNotSelfContained`。画面ロックのまま日をまたぎ、翌日最初の書き込みが解錠だと、
翌日のファイルは locked の無い unlocked で始まる。同時に続いていた capture_failed は、0 時ではなく解錠の時刻に
"carried over" として書かれる。実データでは、日のファイルの中に始まりの無い解く行が 54 行、
0 時 5 分より後に書かれた "carried over" が 93 行あった。

## Y OCRLayout（macOS）

| ID | 条件 | 確かめ方 | 結果 |
|---|---|---|---|
| Y1 | `joinRows` → `groupLines` → `readingOrder` で、空白以外の文字が欠けも増えもしない | 試験 120 回（境目なしと、合成した境目つきの画面） | 成立 |
| Y2 | 出力の行数は、空白だけでない行を joinRows がつないだ数と同じ。保存する本文の空でない行の数とも同じ | 試験 120 回 | 成立 |
| Y3 | 画像の外にはみ出した箱でも、境目の地図の添字が範囲内に収まり落ちない | 試験 500 組 | 成立 |
| Y4 | `readingOrder` の再帰は止まる | 読んで確かめた: 割るたびに左右（上下）とも 1 つ以上のまとまりを持ち、まとまりの数が減る。Y1 の試験でも止まった | 成立 |
| Y5 | `split` と `layoutText`（Vision の型が要る） | なし | 未確認 |

## M MCP サーバー

| ID | 条件 | 確かめ方 | 結果 |
|---|---|---|---|
| M1 | `connect()` で開いた接続からは ocr.sqlite に書けない（INSERT、UPDATE、DELETE、DDL、PRAGMA、VACUUM、FTS5 の特別な INSERT） | hypothesis 60 回。ファイルのバイト列が変わらないことも見る。grep: 書き込みの SQL が無い | 成立 |
| M2 | status・search・timeline は DB を変えない | 試験（空の DB） | 成立 |

`ATTACH` は通る。ocr.sqlite への書き込みではなく、ツールは生の SQL を受け取らないので、反例には数えない。

## 確かめていないこと

- 端末の TZ が撮影の途中で変わった場合（F1・F2）
- Swift と Kotlin の二重実装が同じ答えを返すこと（`FrameBlackness`、`BlackoutLog`、`CaptureFile`）。読み比べただけ
- `ForegroundAppLog`（`org.json` と `Context` を使うので JVM の試験から呼べない）
- `CaptureService` の `.tmp` から rename する書き込みが途中で落ちたときの状態
- `RemoteServer` の合鍵の比較が時間で漏れないこと（S7）
- macOS の `Retention.swift` の事後条件（R1〜R4 は Kotlin 側だけ）
- `KeyLog`、`TextArchive`（両方）、`scripts/` の解析スクリプト（`contextcap-mcp.py` 以外）
- Android の ML Kit が Google に送る通信の中身（CLAUDE.md の Unknowns と同じ）

## 件数

ID は 48 件。結果ごとの内訳は次のとおり。

| 結果 | 件数 | ID |
|---|---|---|
| 成立 | 36 | F5、F6、D1〜D10、R1〜R6、O1、O2、S1〜S6、B1、B2、L3、L6、Y1〜Y4、M1、M2 |
| 反例あり | 9 | F1、F2、F3、F4、O3、B3、L1、L4、L5 |
| 未確認 | 3 | S7、B4、Y5 |

反例のうち F3 と B3 は、撮影の経路では作られない入力でだけ起きる。
F1・F2・F4 は夏時間のある TZ でだけ起き、本人の端末（Asia/Tokyo）では起きない。
成立に数えたもののうち D4（NUL）、O1（対のないサロゲート）、O2（形式外の stem）は、契約の外の入力でだけ破れる。
