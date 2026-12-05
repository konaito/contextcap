# 暗黙の不変条件

コードが黙って前提にしている条件を並べ、1 件ずつ成り立つ証拠か破れる反例を付けた一覧。
調べたのは 2026-12-05 の `main`（8c2f5b7）。反例はこの調査では直していない。
F3 と、F1 のうち同じ名前の上書きは、後で PR #48 で直した。

## 結果の区分

確かめ方は強い順に次の 4 つ。

| 確かめ方 | 意味 |
|---|---|
| 証明 | z3 で、手で写したモデルについて否定が unsat になった。コードそのものの証明ではないので、同じ性質を実コードの試験でも確かめた |
| 全数 | 実コードを、関係する入力の全部で走らせた |
| 試験 | 実コードに対する property test（生成と縮小つき）。回数は各行に書き、回った回数も試験の中で確かめている |
| 実データ | `~/ContextCap-analysis/ocr.sqlite` などを読むだけで数えた。件数は 2026-12-05 時点 |

結果は 4 つに分けた。

| 結果 | 意味 |
|---|---|
| 成立 | どの確かめ方でも破れなかった |
| 反例 | 破れる入力を見つけた。再現の試験かコマンドを添える |
| 未確認 | 確かめる手段を持っていない |
| 直した | 反例を見つけた後に直した。直した PR と、直す前に落ちて直した後に通った試験を各行に書く |

「契約の外」は、撮影の経路では作られない入力で破れるもの。実害の見込みは各行に書く。

## 道具

| 用途 | 選んだもの | ライセンス・版 | 比べた候補と外した理由 |
|---|---|---|---|
| Kotlin の property test | kotest-property | Apache-2.0（GitHub の判定）、6.2.7（2026-11） | jqwik 1.10.2 は JUnit Platform のエンジンで、既存の JUnit4 の試験 13 クラスの走らせ方を変える必要がある。kotest-property は JUnit4 のまま `runBlocking { checkAll(...) }` で呼べる |
| Swift の property test | swift-property-based（x-sheep） | MIT（GitHub の判定）、2.1.0 | 同時に進めている cc-bugprop の選定（`macos/Package.swift` の testTarget `ContextCapTests`）にそろえた |
| Python の property test | hypothesis | MPL-2.0（PyPI の license_expression）、6.170 | `uv run --with` で入る |
| 証明 | z3-solver | MIT（リポジトリの LICENSE.txt）、4.15.4 | `uv run --script` で入る。lean と kani は手元にあるが、Swift と Kotlin のコードには直接使えない。Dafny は入っていない |

## 走らせ方

```bash
cd android && ./gradlew :app:testDebugUnitTest --tests "*Invariant*"   # Kotlin（Invariant*Test）
cd macos && swift test --filter Invariant                               # Swift（Tests/ContextCapTests/Invariant*）
uv run --script scripts/invariants/proofs.py                            # z3
uv run --with pytest --with hypothesis --with "mcp>=2.3,<3" pytest -q scripts/invariants/test_mcp_readonly.py
scripts/invariants/check-data.py files    # 実データの jsonl と画像の名前。読むだけ。数秒
scripts/invariants/check-data.py db       # ocr.sqlite を一時ディレクトリに写して数える。元の DB は写すときに読むだけ
```

`check-data.py` は件数と日付だけを出し、OCR の本文は出さない。実データの反例は、この出力の該当行で再現できる。

素通りの試験になっていないことを、製品のコードを一時的に壊して確かめた（確かめた後に戻した）。
`OCRStore` の範囲を延ばす条件を外すと D1 が落ち、`GapLog` の重複の検査を外すと L4 が落ち、
`Retention.kt` の並びを新しい順にすると R2・R3 が落ちた。
分岐に届いているかは、試験の中で数えて 0 でないことを確かめている（S3 の 200、B2 の反転、L1 の先頭の end、L4 の書き直し）。

## 仕様か偶然かの判断

F1〜F4、L1、L5、D6 の 2 文字以下の扱いは、破れる入力が仕様か偶然かをコードから決められなかった。
本人の「判断は UX を重視」を受けて親エージェント（meta-86）が決めた。
基準は、本人が画面で見るものと、Claude Code が記録を読んだときの結果。

| ID | 判断 | 理由 | issue |
|---|---|---|---|
| F1・F2・F4 | 偶然。反例として扱う | 上書きは記録が消える方向の失敗で、旅行で TZ が変わることもある。いまの利用は Asia/Tokyo だけなので優先度は低い | [#35](https://github.com/konaito/contextcap/issues/35) |
| F3 | 文書が正しい。両実装を「規約外なら nil / null」にそろえる | Kotlin と Swift で結果が違うのが一番まずい | [#36](https://github.com/konaito/contextcap/issues/36) |
| L5 | 約束の破れとして扱う | Claude Code は 1 日分のファイルだけを読むことが多く、始まりの無い行があると区間を読み違える | [#37](https://github.com/konaito/contextcap/issues/37) |
| L1 | 反例として扱う | 終わりが不明なまま次の start が来ると、区間の長さを読み違える | [#38](https://github.com/konaito/contextcap/issues/38) |
| D6 | 偶然。2 文字以下も大文字小文字を区別しない方にそろえる | 同じ画面が abc では当たり ab では当たらない理由が、利用者には分からない | [#39](https://github.com/konaito/contextcap/issues/39) |

この PR では直さない。O3 [#40](https://github.com/konaito/contextcap/issues/40)、L4 [#41](https://github.com/konaito/contextcap/issues/41)、B3 [#42](https://github.com/konaito/contextcap/issues/42) も issue にした。

## 範囲の外

過去に直した不具合の再発防止は cc-bugprop（`chore/bug-property-tests`）の範囲なので、ここでは試験を書いていない。
撮影時刻を属性ではなくパスから読む件、`.gN` 接尾辞、OverlayPackages の誤帰属、FrameBlackness のダークモード、
failed と壊れた行を削除の判断に使わない件、同じ端末からの接続を 403 にする件がこれに当たる。

## F 保存形式

| ID | 場所 | 条件 | 依存しているコード | 確かめ方 | 結果 |
|---|---|---|---|---|---|
| F1 | `CaptureFile`（両方） | 名前から撮影時刻へ戻すと元の時刻（ミリ秒）になる | `Retention` の古さの判定、`frames.ts` | 試験 5,000 回（Asia/Tokyo、2020〜2040 年） | 反例 [#35](https://github.com/konaito/contextcap/issues/35)。夏時間の無い TZ では成立。同じ名前による上書きは直した（PR #48）。名前から片方の時刻しか戻らない点は残る |
| F2 | `CaptureFile`（両方） | 名前の文字列順が撮影時刻の順 | `StatsStore.rescan`、`AppUsageIndex`、`CaptureBrowser`、`RemoteServer.listing` | 試験 5,000 組（Asia/Tokyo） | 反例 [#35](https://github.com/konaito/contextcap/issues/35)。夏時間の無い TZ では成立 |
| F3 | `CaptureFile.captureDate(Of)` | 規約外の名前なら nil / null（文書の約束） | 文書だけ | 試験 5,000 回（規約どおりの名前は往復する）。規約外の名前 19 件と規約どおりの名前 6 件の同じ表を両方に入れた。実データ 945,644 件を両方の実装に通した | 直した（PR #48、[#36](https://github.com/konaito/contextcap/issues/36)） |
| F4 | `StatsStore.rescan` | 最古・最新が全画像の撮影時刻の最小・最大 | ホーム画面の期間の表示 | 試験 300 回（Asia/Tokyo） | 反例 [#35](https://github.com/konaito/contextcap/issues/35)。夏時間の無い TZ では成立 |
| F5 | 実ファイル | 日付ディレクトリと画像の名前が規約どおり | F1〜F4 の全部 | 実データ: Mac 30,320 枚、Android の回収分 43,586 枚 | 成立 |
| F6 | `frames` | `day`・`base`・`gen`・`ts` が `path` の名前と一致する（`ts` は Asia/Tokyo で読む） | `TextArchive`、`contextcap-mcp.py` の時刻 | 実データ 823,988 行 | 成立 |

F1・F2・F4 は `InvariantCaptureFileTest` と `InvariantLogsTest` で再現できる。
America/New_York の 2026-11-01 01:30 EDT と 01:30 EST は同じ名前になり、名前からは EST 側の時刻しか戻らない。
PR #48 の前は、後の撮影が先の撮影のファイルを上書きしていた。
いまは保存先を `CaptureFile.saveURL` / `saveFile` で決め、同じ基底名の画像（`.gN` を含む）があれば空いている名前まで 1 ms ずつ進める。
この部分は `saveURLSkipsTakenNames`・`dstFallBackKeepsEveryCapture`（Swift）と `F1 同じ名前の画像があれば保存先は別の空いている名前`・`F1 夏時間の終わりでも撮った枚数だけ画像が残る`（Kotlin）で確かめている。
名前の順と時刻の順のずれ（F2・F4）と、名前から片方の時刻しか戻らない点は、名前の形式を変えないと直らないので残した。
文字列順では 01:30 EDT の撮影が 01:25 EST の撮影より後になる。
StatsStore は文字列順で最古を選ぶので、01:50 EDT と 01:20 EST の 2 枚があると後の撮影を最古と出す。
本人の端末は Asia/Tokyo で夏時間が無い。配布版を夏時間のある地域で使う人と、旅行で TZ が変わったときに当たる。
TZ が変わった場合は試していない（未確認）。

F3 は、PR #48 の前は両方とも `2026-1-5/120000_000.jpg` を受け付けた（`2026-01-05` と読む）。
末尾に余分な文字がある `120000_000x.jpg` は Kotlin だけが受け付け（`SimpleDateFormat.parse` は読めた所で止まる）、全角の数字は Swift だけが受け付けた。
いまは両方とも、日付ディレクトリ名を `YYYY-MM-DD`、基底名を `HHmmss_SSS`（ASCII の数字だけ）の形で照合してからパースする。
試験は `captureDateRejectsNonCanonicalNames`（Swift）と `F3 規約外の名前は null`（Kotlin）で、同じ表を見る。
直した後の実装に、Mac の撮影ルート 30,899 枚、`ocr.sqlite` の `frames.path` 825,500 件（`.g1` 24,274 件を含む）、Android の回収分 44,393 枚、回収時の端末の一覧 44,852 件を通し、両方とも nil / null は 0 件だった（2026-12-05）。
アプリは `dayDirName` と `timeStem` で桁をそろえた名前しか作らないので、撮影の経路では起きていなかった。

## D ocr.sqlite（schema 2）

場所はどれも `OCRStore.swift`（書き手）と `scripts/ocr-compact.py`（移行）。

| ID | 条件 | 依存しているコード | 確かめ方 | 結果 |
|---|---|---|---|---|
| D1 | 範囲 `line_runs(l, a, b)` の中のどの本文 `t`（a ≤ t ≤ b）も、行 `l` を含む | `matchingTextIDs(Short)`、`contextcap-mcp.py` の `BETWEEN` | 試験 150 回（本文の列を insert）。実データ: 全本文 585,814 件 | 成立 |
| D2 | 本文のどの行も、ちょうど 1 つの範囲に入る | 同上（取りこぼしが無いこと） | 試験 150 回。実データ: 全本文 585,814 件。Σ(範囲の長さ) = Σ(本文ごとの相異なる行数) = 60,765,146 も一致 | 成立 |
| D3 | 範囲は first ≤ last で、同じ行の範囲は重ならない | `internText` の「最新の範囲 1 つだけを延ばす」 | 試験 150 回。実データ 15,189,749 範囲 | 成立 |
| D4 | `lines.text` と `texts.line_ids` に重複が無い。`texts.id` は 1 から隙間なく連番。行は改行を含まない | `internLine`・`internText` の引き当て、D1 の帰納 | 試験 150 回。実データ（lines 5,323,190、texts 584,997） | 成立。契約の外で反例（NUL） |
| D5 | `shots.text` は書いた本文を返す。`text_id` が NULL ⇔ 本文が空。ok なら text_id あり、ok 以外は NULL、empty は lines = 0 | `shots` ビュー、`TextArchive` | 試験 150 回。実データ 823,988 行 | 成立 |
| D6 | 3 文字以上の語の検索は、行を大文字小文字を無視して部分一致で探した結果と同じ | 検索全般（「旧形式と同じ結果」の約束） | 試験 150 回 × 12 語（3 文字以上 7 語、2 文字以下 5 語は #49 で足した）。実データ: 実在の行から切り出した 40 語 × 全行（3 文字以上だけ） | 成立。2 文字以下とは大文字小文字の扱いが違う [#39](https://github.com/konaito/contextcap/issues/39)。直した（[#49](https://github.com/konaito/contextcap/pull/49)、ASCII だけ） |
| D7 | `lines.key`・`texts.key` は本文の SHA-256 の先頭 8 バイトを big-endian の符号付き整数にした値（Swift と `ocr-compact.py` で同じ） | 辞書の引き当て、移行 | 証明（畳み込み = 8 バイトの連結）。実データ: lines 全行、texts 2 万件を無作為抽出 | 成立 |
| D8 | 参照が切れていない（frames → texts、texts の各要素 → lines、line_runs → lines と texts の id の範囲、lines_fts の文書数 = lines） | `shots` ビュー、検索 | 実データ（要素 70,761,145 個） | 成立 |
| D9 | `frames.lines` = 本文の空でない行の数（空行はまとまりの区切り） | 行数の集計 | 試験（Y2）。実データ: ok の 787,493 行 | 成立 |
| D10 | `PRAGMA quick_check` | 全部 | 実データ | 成立 |

D1 は帰納法でも言える。`internText` が新しい本文に `id = max + 1` を振り、その本文に含まれる行 `l` についてだけ、
`last_text = id - 1` で終わる最新の範囲を `id` まで延ばすか、`(l, id, id)` を足す。
延ばす範囲は直前の本文 `id - 1` まで `l` を含んでいた（帰納の仮定）ので、延ばした後も範囲の中はすべて `l` を含む。
本文は消さず、書き込みは `BEGIN IMMEDIATE` で 1 本ずつなので、連番は崩れない（D4 の実データとも一致）。
この議論は「書き手が `internText` か `ocr-compact.py` の 2 つだけ」を前提にしている。

D4 の反例は `InvariantOCRStoreTests.nulInLineBreaksDictionaryUniqueness`。
`sqlite3_bind_text` に長さ -1 を渡しているので、`a<NUL>b` は `a` として入り、key は `a<NUL>b` で計算される。
その後に `a` を書くと key が違うので別の行になり、`lines` に同じ text の行が 2 つできる。本文も往復しない。
Vision の出力に NUL は出ないので、撮影の経路では起きない。

D6 の補足（[#39](https://github.com/konaito/contextcap/issues/39)）。3 文字以上は FTS5 の trigram（大文字小文字を区別しない）、
2 文字以下は `instr`（区別する）で引いていた。`ABC` だけの画面は `abc` では当たり、`ab` では当たらなかった。
[#49](https://github.com/konaito/contextcap/pull/49) で 2 文字以下を `LIKE` の走査に変え、ASCII の大文字小文字を区別しない方にそろえた
（`shortAndLongQueriesFoldAsciiCaseAlike`、`scripts/invariants/test_mcp_search_case.py`）。
`LIKE` は ASCII しか畳まないので、Ä、ギリシャ文字、全角の英字の大文字小文字は 2 文字以下でだけ区別が残る（`shortQueriesStillDistinguishNonAsciiCase`）。

## R Retention

| ID | 場所 | 条件 | 依存しているコード | 確かめ方 | 結果 |
|---|---|---|---|---|---|
| R1 | `Retention.kt` | 消すのは文字が確定した画像だけ | 「OCR 済みでない画像は消さない」の約束 | 試験 400 回 | 成立 |
| R2 | `Retention.kt` | sweep の後、文字が確定した画像が残っているなら、それらは保持期間内で、合計は上限以下（超えていたときは既定の `targetBytes` 以下） | 容量の上限、撮影のたびに全走査しないこと | 試験 400 回（既定の `targetBytes` を通す） | 成立 |
| R3 | `Retention.kt` | 残った確定済みの画像は、消した画像より古くない（古い順に消す） | 同上 | 試験 400 回 | 成立 |
| R4 | `Retention.kt` | jpg 以外（apps.jsonl など）は消さない。結果の枚数とバイト数は実際に消した分と一致する | `StatsStore.recordDeletion` | 試験 400 回 | 成立 |
| R5 | `Retention.kt` | 下げる先 `budget / 10 * 9` は 0 以上で上限以下。Long を超えない | R2 | 証明（0 ≤ budget ≤ Long.MAX） | 成立 |
| R6 | `Retention`（両方） | 「保持期間外でも上限超過でもない最初の 1 枚」で break しても、最後まで見たときと消す集合が同じ | R2、R3 | 証明（8 枚まで、時刻・大きさ・確定済みかは任意）。並べ替えの前提を外すと反例が出ることも確かめた | 成立 |

macOS の `Retention.swift` は同じ形のコードを読んで R6 のモデルに当てはまることを見ただけで、R1〜R4 の試験は Kotlin 側だけ。

## O ocr.jsonl（Android）

| ID | 場所 | 条件 | 依存しているコード | 確かめ方 | 結果 |
|---|---|---|---|---|---|
| O1 | `OcrLog.append` / `parseLine` | 書いた 1 件はファイルを通しても同じ値に戻り、1 件 1 行になる | テキスト閲覧、回収後の解析 | 試験 3,000 回（制御文字、引用符、改行、かな） | 成立。契約の外で反例（対になっていないサロゲートは `?` になる） |
| O2 | `textSecuredStems` / `indexedStems` | 書き込みが途中で切れても、削除してよいと判断した stem は「読んだ」stem に含まれる | Retention と追いつきの OCR | 試験 1,000 回（切れる位置は任意）。実データ: Android の回収分 65 日 262,780 行（JSON として読めた行） | 成立。形式外の文字列が入る反例は O3 と同じ修正で無くなった（ブランチ `fix-android-38-40-42-44`） |
| O3 | `textSecuredStems` | 削除してよいのは、その stem 自身の行が status まで書けた画像だけ | Retention | 試験（下の入力と、切れる位置が任意の 2,000 回）。実データの壊れた行の形を調べた | 反例 [#40](https://github.com/konaito/contextcap/issues/40)。直した（ブランチ `fix-android-38-40-42-44`） |

O3 の反例は次の形だった。いまは `InvariantOcrLogTest` の `O3` の 2 件が、直った形を確かめている。
`{"t":"120000_000",…,"bytes":95` まで書いて落ちた行の後ろに、次の 1 件が改行なしで続くと、
`parseFlatObject` は数値の欄を `,` まで読むので、2 行が 1 件として読める。
その結果、120000_000 に次の行の status（ok）と本文が付き、Retention は 120000_000 の画像を消せる。
120000_000 の本文は記録されていないので、その画面の文字は残らない。
実データの壊れた行は 2 行で、どちらもこの形ではなかった。行頭に NUL が 1,400 字以上続き、その後に 1 件ぶんの完全な記録がある。
その stem は後で読み直され、ファイルの末尾に正しい行がある。
Retention が実際に画像を消すところは、cc-bugprop が JVM の試験で再現した（#34 の `tests/property/README.md`、deleted=1）。
直し方は、文字列でない値を整数（`-?\d+`）だけ受け付け、ほかの文字が混じる行を捨てること。
回収分の ocr.jsonl 113 日 438,797 行は、直す前と同じ件数を読めた（文字列でない値は全部整数だった）。

O2 の反例は `{"t":` まで書いて落ちた場合で、`{"t":"120010_000"` が確定済みの集合に入っていた。
どの画像の名前とも一致しないので、消える画像は増えなかった。O3 と同じ修正で、この行は読めない行として捨てる。

## S RemoteServer と合鍵（Android）

| ID | 場所 | 条件 | 依存しているコード | 確かめ方 | 結果 |
|---|---|---|---|---|---|
| S1 | `RemoteServer.resolve` | 返すのは root の下（canonical）の、`.tmp` でないものだけ | 端末の外に記録以外を出さないこと | 試験 5,000 回（`..`、`%2e`、root の外を指すリンクを混ぜる） | 成立 |
| S2 | `RemoteServer` | どんな要求でも端末の木（ファイルの中身とリンク）は変わらない | `INTERNET` 権限を足した前提 | 試験 300 要求（PUT・DELETE・MOVE などを含む）。grep: RemoteServer.kt にファイルを書く API が無い | 成立 |
| S3 | `RemoteServer` | 正しい合鍵が無い要求に 200 を返さない。200 は GET と HEAD だけ | tailnet の他の端末から読ませないこと | 試験 300 要求（200 に届いた回数が 0 でないことも確かめる） | 成立 |
| S4 | `RemoteAccess.newToken` | 合鍵は 43 文字の base64url で、URL にそのまま載る | `RemoteAccess.url` | 試験 2,000 回 | 成立 |
| S5 | `TailnetAddress` | 拾う IPv4 は 100.64.0.0/10 だけ | 待ち受けるアドレス | 証明（ビット演算 ⇔ 範囲）。全数（先頭 2 オクテットの 65,536 通り） | 成立 |
| S6 | `TailnetAddress.pick` | 返すのは Tailscale の IPv6（fd7a:115c:a1e0::/48）を持つインターフェースの、100.64.0.0/10 の IPv4。候補があれば null にしない | モバイル回線の CGNAT に口を開けないこと | 試験 5,000 回 | 成立 |
| S7 | `RemoteServer.authorized` | 合鍵の比較にかかる時間が、一致した文字数で変わらない | 合鍵を推測させないこと | `MessageDigest.isEqual` を使っていることを読んだだけ | 未確認 |

## B FrameBlackness

場所は `FrameBlackness.kt` と `FrameBlackness.swift`。依存しているのは、黒い画面を保存せずに捨てる判定（`CaptureService`、`CaptureManager`）。

| ID | 条件 | 確かめ方 | 結果 |
|---|---|---|---|
| B1 | 輝度は 0〜255 で、途中の値は Int を超えない。1 画素の画面は輝度 16 以下のときだけ情報なし | 証明。全数（Kotlin、2^24 色 × alpha 4 通り） | 成立 |
| B2 | 画素を暗くしても「情報なし」は「情報あり」に変わらない | 試験 2,000 回。輝度の単調性は証明 | 成立 |
| B3 | 大きさが合わない入力では例外を出さず false | 試験 2,000 回（小さい大きさ）と、積が Int を超える大きさ（Kotlin 2,000 回、Swift 500 回）。桁あふれは z3 で探した | 反例 [#42](https://github.com/konaito/contextcap/issues/42)。契約の外。両方直した（ブランチ `fix-android-38-40-42-44`） |
| B4 | Swift と Kotlin の判定が同じ | コードを読み比べただけ | 未確認 |

B3 の反例は、width × height が Int を超えると検査をすり抜けること。
Kotlin は `isUninformative(IntArray(0), 65536, 65536)` で ArrayIndexOutOfBoundsException を出していた。掛け算を Long にして直した。
Swift は `width: 1 << 32, height: 1 << 32` の掛け算でトラップしてプロセスが落ちていた。`multipliedReportingOverflow` で掛け、桁あふれなら false にして直した（`blacknessDoesNotTrapOnOverflowingSize` が別プロセスで確かめる）。
呼び出し側は 160px 以下に縮めてから渡し、その範囲では桁あふれしないことを証明した（`proofs.py` の B3'）。撮影の経路では起きない。

## L 変化点のログ

| ID | 場所 | 条件 | 依存しているコード | 確かめ方 | 結果 |
|---|---|---|---|---|---|
| L1 | `BlackoutLog`（両方） | 1 日のファイルの中で start と end が交互 | 黒い区間を復元する解析 | 試験（Kotlin 500 回、Swift 300 回）。実データ: Mac 84 日 395 行、Android の回収分 63 日 14,867 行 | 反例 [#38](https://github.com/konaito/contextcap/issues/38)。1 つのプロセスの中では成立。Kotlin は直した（ブランチ `fix-android-38-40-42-44`） |
| L3 | `AppUsageIndex.packageAt` | その時刻以前で最も新しい記録のパッケージ。同じ時刻は後に書いた方 | アプリ別の集計・一括削除・撮影除外 | 試験 3,000 回 | 成立 |
| L4 | `GapLog` | 1 つのプロセスの中で、異常状態とそれを解く状態が交互（日をまたいだ書き直しを除く） | 離席とスリープを分ける解析 | 試験 300 回。実データ: 108 日 6,644 行 | 反例 [#41](https://github.com/konaito/contextcap/issues/41)（実データ、原因未確認）。直した（[#49](https://github.com/konaito/contextcap/pull/49)） |
| L5 | `GapLog` の文書 | 日ごとのファイルだけ見れば区間が復元できる | 同上 | 試験（下の入力）。実データ | 反例 [#37](https://github.com/konaito/contextcap/issues/37)。直した（[#49](https://github.com/konaito/contextcap/pull/49)、何も書かない日のファイルは作らない） |
| L6 | `apps.jsonl`（Android） | 追記の順に `t` が増える | なし（AppUsageIndex は並べ直す） | 実データ: 64 日 24,693 行 | 成立 |

L1 は、Android の実データに start が 2 行続く所が 20 か所ある（`check-data.py files` の L1 の行）。end が 2 行続く所は無い。
`BlackoutLog` の状態はメモリにしか無く、サービスが作り直されると黒の区間の end を書かないまま start を書く。
20 か所のうち 19 か所は、2 つの start の間に保存された画像（jpg か ocr.jsonl の行）があった。
1 つのインスタンスなら、黒の後の最初の情報ある画面で end を書く（書けなければ次の撮影で書き直す）ので、
start を書いたインスタンスとその画像を撮ったインスタンスは別だったと分かる。残りの 1 か所は間に画像が無く、2 分 17 秒の間に作り直されたとすれば説明がつく。
作り直しのきっかけ（sub の OFF/ON、uiautomator、プロセスの終了、入れ替え）は分けられていない。
Kotlin の `BlackoutLog` は、最初の 1 枚でその日以前で最も新しい blackouts.jsonl の最後の状態を読み、作り直さずに続いた場合と同じ行を書くようにした（ブランチ `fix-android-38-40-42-44`）。
Swift の `BlackoutLog` は変えていないので、作り直しの後の動きは Kotlin と違う。Mac の実データには同じ形が無い。
黒のまま日をまたいで抜けると、翌日のファイルは end で始まる（試験と、実データの Mac で 3 日）。これはコードの文書どおり。

L4 は、実データに 1 か所、screens_off が screens_on の無いまま 2 回続く所がある（`check-data.py files` の L4 の行）。間に app_start は無い。
`GapLog.record` は状態を先に進めてから書き、書き込みの失敗を見ない（`BlackoutLog` は成功したときだけ状態を進める）。
screens_on の書き込みが失敗すればこの形になるが、確かめていない。
[#49](https://github.com/konaito/contextcap/pull/49) で、書けたときだけ状態を進める形にした（`gapStateDoesNotAdvanceWhenWriteFails`、
書き込みの失敗を差し込む `gapDayFilesAreSelfContainedEvenWhenWritesFail`）。実データの 1 か所は直す前のアプリが書いた分なので残る。

L5 の反例は、画面ロックのまま日をまたぎ、翌日最初の書き込みが解錠だと、
翌日のファイルは locked の無い unlocked で始まること。同時に続いていた capture_failed は、0 時ではなく解錠の時刻に
"carried over" として書かれた。実データでは、日のファイルの中に始まりの無い解く行が 54 行、
0 時 5 分より後に書かれた "carried over" が 93 行あった。
[#49](https://github.com/konaito/contextcap/pull/49) で、日付が変わったら続いている異常状態をその日の 0 時の時刻で先頭に書く形にした
（`gapDayFileStartsWithCarriedStatesAtMidnight`、`gapDayFilesAreSelfContainedEvenWhenWritesFail`）。
何も書かない日（丸 1 日スリープした日など）のファイルは作らず、書き直しは次に書く日の 0 時に付く（`gapSkippedDayHasNoFile`）。
空の日にもファイルを作るかは決めていない。実データの 54 行と 93 行は直す前のアプリが書いた分なので残る。

## Y OCRLayout（macOS）

場所は `OCRLayout.swift`。依存しているのは、保存する本文（`OCRIndexer.process` → `ocr.sqlite`）。

| ID | 条件 | 確かめ方 | 結果 |
|---|---|---|---|
| Y1 | `joinRows` → `groupLines` → `readingOrder` で、空白以外の文字が欠けも増えもしない | 試験 120 回（境目なしと、合成した境目つきの画面） | 成立 |
| Y2 | 出力の行数は、空白だけでない行を joinRows がつないだ数と同じ。保存する本文の空でない行の数とも同じ | 試験 120 回 | 成立 |
| Y3 | 画像の外にはみ出した箱でも、境目の地図の添字が範囲内に収まり落ちない | 試験 500 組 | 成立 |
| Y4 | `readingOrder` の再帰は止まる | 読んで確かめた: 割るたびに左右（上下）とも 1 つ以上のまとまりを持ち、まとまりの数が減る。Y1 の試験でも止まった | 成立 |
| Y5 | `split` と `layoutText`（Vision の型が要る） | なし | 未確認 |

## M MCP サーバー

場所は `scripts/contextcap-mcp.py`。依存しているのは「どれも書き込まない（DB は mode=ro で開く）」の約束。

| ID | 条件 | 確かめ方 | 結果 |
|---|---|---|---|
| M1 | `connect()` で開いた接続からは ocr.sqlite に書けない（INSERT、UPDATE、DELETE、DDL、PRAGMA、VACUUM、FTS5 の特別な INSERT） | hypothesis 60 回。ファイルのバイト列が変わらないことも見る。grep: 書き込みの SQL が無い | 成立 |
| M2 | status・search・timeline は DB を変えない | 試験（空の DB） | 成立 |

`ATTACH` は通る。ocr.sqlite への書き込みではなく、ツールは生の SQL を受け取らないので、反例には数えない。

## ほかの PR で見つかったもの

cc-bugprop（#34）の試験の中で見つかり、ここでは確かめていないもの。

| 場所 | 中身 | 確かめた範囲 | issue |
|---|---|---|---|
| sub の `ResumedActivities` | PAUSED を経ない STOPPED が、途中のスワイプで残った PAUSED から 10 秒以内に来ると、RESUMED が 1 つ残る。決済アプリで起きると OFF のまま戻らず、記録が止まる | モデル上の反例。実機では未確認。パッケージ名とクラス名ごとの数え方では、同じイベント列で正解が違う 2 つの並びがある（`ResumedActivitiesTest.directStopIsIndistinguishableFromSameClassCleanup`）ので、直し方は判断待ち | [#44](https://github.com/konaito/contextcap/issues/44) |

## 確かめていないこと

- 端末の TZ が撮影の途中で変わった場合（F1・F2）
- Swift と Kotlin の二重実装が同じ答えを返すこと（`FrameBlackness`、`BlackoutLog`）。読み比べただけ
- `ForegroundAppLog`（`org.json` と `Context` を使うので JVM の試験から呼べない）
- `CaptureService` の `.tmp` から rename する書き込みが途中で落ちたときの状態
- `RemoteServer` の合鍵の比較が時間で漏れないこと（S7）
- macOS の `Retention.swift` の事後条件（R1〜R4 は Kotlin 側だけ）
- `KeyLog`、`TextArchive`（両方）、`scripts/` の解析スクリプト（`contextcap-mcp.py` 以外）
- Android の ML Kit が Google に送る通信の中身（CLAUDE.md の Unknowns と同じ）

## 件数

ID は 47 件。結果ごとの内訳は次のとおり。

| 結果 | 件数 | ID |
|---|---|---|
| 成立 | 35 | F5、F6、D1〜D10、R1〜R6、O1、O2、S1〜S6、B1、B2、L3、L6、Y1〜Y4、M1、M2 |
| 反例 | 8 | F1、F2、F4、O3、B3、L1、L4、L5 |
| 未確認 | 3 | S7、B4、Y5 |
| 直した | 1 | F3（PR #48） |

反例のうち B3 は、撮影の経路では作られない入力でだけ起きる。
反例のうち O3、L1（Android）と B3（Kotlin と Swift）は直した（ブランチ `fix-android-38-40-42-44`）。
F1・F2・F4 は夏時間のある TZ でだけ起き、本人の端末（Asia/Tokyo）では起きない。F1 のうち上書きは PR #48 で直した。
成立に数えたもののうち D4（NUL）と O1（対のないサロゲート）は、契約の外の入力でだけ破れる。O2（形式外の stem）も同じだったが、O3 の修正で破れなくなった。
D6 は成立だが、2 文字以下の語とは大文字小文字の扱いが違う（[#39](https://github.com/konaito/contextcap/issues/39)）。
