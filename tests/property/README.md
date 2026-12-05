# 過去の不具合の property test

これまでに直した不具合を1件ずつ property test にした。試験は入力を生成して、直した後の性質が崩れないことを確かめる。各試験は、直す前のコードに戻すと落ちることを確かめてある。

## 流し方

```bash
cd macos && swift test                       # macOS（swift-testing + swift-property-based）
cd android && ./gradlew :app:testDebugUnitTest :sub:testDebugUnitTest   # Android（kotest-property）
./tests/property/run.sh                      # Python（hypothesis。uv が一時環境に入れる）
./tests/property/revert-check.sh             # macOS と Python の試験を、直す前に戻して落ちるか見る
```

`revert-check.sh` は使い捨ての worktree（`~/Documents/contextcap.wt/bugprop-revert`）で1件ずつ修正の hunk を戻し、その試験だけを流す。出力は本体 checkout の `artifacts/bug-property-tests/` に残る。試験が通ってしまったら終了コードが 1 になる。Android の分は、下の表の「直す前で落ちたか」の欄に戻し方を書いた。

試験は一時ディレクトリと合成データだけを使う。`~/ContextCap/`、`ocr.sqlite`、端末内の記録は開かない。

## 道具

| 言語 | 選んだもの | ライセンス | 最終リリース | 選ばなかったもの |
|---|---|---|---|---|
| Kotlin | kotest-property | Apache-2.0 | 6.2.7（2026-11-11） | jqwik（EPL-2.0、JUnit Platform が要る。既存の試験は JUnit4）、junit-quickcheck（MIT、最後の版が 1.0 で 2024-11 以降更新なし） |
| Swift | swift-property-based（x-sheep） | MIT | 2.1.0（2026-11-25） | SwiftCheck（MIT、最後の版が 2019-03、XCTest 前提）、swift-gen（MIT、2025-08、生成だけで縮小と実行器が無い） |
| Python | hypothesis | MPL-2.0 | 6.170.28（2026-12-04） | 候補なし（定番） |

swift-property-based は利用者が少ない（GitHub の星 26）。swift-testing の上で動き、縮小を持つ候補がほかに無かった。

## 拾い方

`git log --all` の全 90 コミットの題と本文、PR 31 件の題と本文、issue 2 件を読んだ。fix・修正・直す を含むものに加え、feat や docs の本文で直したと書かれているものも拾った。初回コミット（8dfe14f）より前に直した不具合は、README と CLAUDE.md の記述から拾った。これらは直す前のコードが git に無いので、直す前の動きを README の記述から小さく再現して落ちるかを見た。

## 一覧

「直す前で落ちたか」の欄の R の番号は `revert-check.sh` の番号で、出力は `artifacts/bug-property-tests/R<番号>.txt` にある。

ANDROID_TABLE_PLACEHOLDER
