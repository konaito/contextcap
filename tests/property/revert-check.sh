#!/usr/bin/env bash
# 過去の不具合の property test が、直す前のコードに戻すと落ちることを1件ずつ確かめる（macOS、Python、Android）。
#
#   ./tests/property/revert-check.sh            # 全件
#   ./tests/property/revert-check.sh R4 R5      # 指定した分だけ
#   ./tests/property/revert-check.sh A1 A2      # Android の分（android-reverts/*.patch を当てる）
#
# 今の HEAD から使い捨ての worktree（~/Documents/contextcap.wt/bugprop-revert）を作り、
# 1件ごとに `git reset --hard` してから修正の hunk だけを直す前の形に戻し、その不具合の試験だけを流す。
# 試験が落ちれば「落ちた（期待どおり）」。通ってしまったら「通った（試験が不具合を捕まえていない）」で、
# 終了コードを 1 にする。出力は本体 checkout の artifacts/bug-property-tests/ に残す（gitignore 済み）。
# 書き換えが当たらなかった（直す前の形に戻せなかった）ときは、黙って進まずに止める。
set -euo pipefail

REPO=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
MAIN=$(git -C "$REPO" worktree list --porcelain | awk '/^worktree /{print $2; exit}')
OUT="$MAIN/artifacts/bug-property-tests"
WT="$(dirname "$MAIN")/$(basename "$MAIN").wt/bugprop-revert"
mkdir -p "$OUT"

if [ ! -d "$WT" ]; then
  git -C "$REPO" worktree add --detach "$WT" HEAD >/dev/null
fi
git -C "$WT" checkout -q --detach "$(git -C "$REPO" rev-parse HEAD)"
# sdk.dir はマシン固有で gitignore されている
[ -f "$WT/android/local.properties" ] || cp "$MAIN/android/local.properties" "$WT/android/local.properties"

# file, old, new: old がちょうど count 回（既定 1）出てくることを確かめてから置き換える
replace() {
  python3 - "$WT/$1" "$2" "$3" "${4:-1}" "${5:-0}" <<'PY'
import sys
path, old, new, count, nth = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5])
s = open(path, encoding="utf-8").read()
n = s.count(old)
if n != count:
    sys.exit(f"replace: {path} に {old!r} が {n} 回ある（{count} 回のはず）。直す前の形に戻せない")
# nth 番目（0 始まり）だけを置き換える
i = -1
for _ in range(nth + 1):
    i = s.index(old, i + 1)
s = s[:i] + new + s[i + len(old):]
open(path, "w", encoding="utf-8").write(s)
PY
}

swift_test() { (cd "$WT/macos" && swift test --filter "$1" 2>&1); }
py_test() { (cd "$WT" && ./tests/property/run.sh -k "$1" 2>&1); }
# 引数は "<module> <--tests の絞り込み>"
gradle_test() {
  local module=${1%% *} filter=${1#* }
  (cd "$WT/android" && ./gradlew ":$module:testDebugUnitTest" --tests "$filter" -q 2>&1 | grep -v '^w:'
   exit "${PIPESTATUS[0]}")
}
# Android の戻し方は差分で持つ（android-reverts/<名前>.patch）。当たらなければ止める
patch_revert() { git -C "$WT" apply "$REPO/tests/property/android-reverts/$1.patch"; }

# 1件: id、説明、戻し方の関数、試験の関数と引数
check() {
  local id=$1 title=$2 revert=$3 runner=$4 filter=$5 expect=${6:-fail}
  if [ ${#ONLY[@]} -gt 0 ] && [[ ! " ${ONLY[*]} " =~ " $id " ]]; then return; fi
  git -C "$WT" reset -q --hard
  git -C "$WT" clean -qfd -e macos/.build
  $revert
  local log="$OUT/$id.txt"
  {
    echo "# $id $title"
    echo "# HEAD $(git -C "$REPO" rev-parse --short HEAD) を直す前の形に戻した差分:"
    git -C "$WT" diff
    echo "# $runner $filter"
  } >"$log"
  set +e
  "$runner" "$filter" >>"$log" 2>&1
  local rc=$?
  set -e
  if [ "$expect" = pass ]; then
    # 速度の修正で、直す前でも結果が同じもの。通るのが正しい
    if [ $rc -eq 0 ]; then echo "通った（直す前でも結果は同じ。期待どおり） $id $title  → $log"
    else echo "落ちた（直す前と結果が違う。想定外） $id $title  → $log"; FAILED=1; fi
  elif [ $rc -ne 0 ]; then
    echo "落ちた（期待どおり） $id $title  → $log"
  else
    echo "通った（不具合を捕まえていない） $id $title  → $log"
    FAILED=1
  fi
}

r1() { # 98e9ba3: indexedKeys が failed も返す
  replace macos/Sources/ContextCap/OCRIndexer.swift \
    'store.existingKeys(excludingFailed: true)' 'store.existingKeys()' 2 1
}
r2() { # 163efe0: reconcile が failed を読み直さない
  replace macos/Sources/ContextCap/OCRIndexer.swift \
    'store.existingKeys(excludingFailed: true)' 'store.existingKeys()' 2 0
}
r3() { # 163efe0: OCR が続けて失敗しても知らせない（自己再起動が無い）
  replace macos/Sources/ContextCap/OCRIndexer.swift '                    onStuck?()' '                    // onStuck?()'
}
r4() { # 65529c1: しきい値に達した 1 回だけ知らせる
  replace macos/Sources/ContextCap/OCRFailureStreak.swift \
    'return count % threshold == 0' 'return count == threshold'
}
r5() { # d60ef12: 破片をつなぐ判定も、境目が上下両方へ延びていることを求める（原本どおり）
  replace macos/Sources/ContextCap/OCRLayout.swift \
    'eitherSide: true).isEmpty' 'eitherSide: false).isEmpty'
}
r6() { # 履歴より前: 撮影時刻をファイル属性（作成日時）から読む
  replace macos/Sources/ContextCap/CaptureFile.swift \
    '        let day = url.deletingLastPathComponent().lastPathComponent
        return parser.date(from: "\(day) \(baseName(of: url))")' \
    '        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.creationDate] as? Date'
}
r7() { # 履歴より前: .gN 接尾辞を知らない素朴なパース
  replace macos/Sources/ContextCap/CaptureFile.swift \
    '    static let legacyGenerationSuffixes: [(gen: Int, suffix: String)] = [
        (gen: 1, suffix: "g1"), (gen: 2, suffix: "g2"), (gen: 3, suffix: "g3"),
    ]' \
    '    static let legacyGenerationSuffixes: [(gen: Int, suffix: String)] = []'
}
r8() { # 履歴より前: 黒いピクセルの割合で判定する
  replace macos/Sources/ContextCap/FrameBlackness.swift \
    '        guard width > 0, height > 0, pixels.count >= width * height else { return false }
' \
    '        guard width > 0, height > 0, pixels.count >= width * height else { return false }
        let dark = pixels.prefix(width * height).filter { luma($0) <= blackLumaMax }.count
        if Bool(true) { return Double(dark) / Double(width * height) >= blackCellRatio }
'
}
r9() { # e1a0c4b: skills.md / skill.md の検索例が shots_fts のまま
  git -C "$WT" checkout -q e1a0c4b^ -- lp/site/skills.md lp/site/skill.md
}
r10() { # 2eb1c23: README.md の検索例が shots_fts のまま
  git -C "$WT" checkout -q 2eb1c23^ -- README.md
}
r11() { # 0154f1f: 時計アプリの直後の 1 行を、何時間後でも捨てる
  git -C "$WT" show 0154f1f^:scripts/screentime.py >"$WT/scripts/screentime.py"
}
r12() { # 82dce96: PR #16 の lp/site（ルート始まりのパスと旧ドメイン）
  git -C "$WT" checkout -q e1a0c4b -- lp/site
}

r13() { # 6fb590b: 一時停止は撮影だけを止め、キー記録は止めない（再開も撮影だけ）
  replace macos/Sources/ContextCap/RecordingToggle.swift \
    'return [.pauseCapture, .stopKeyLog]' 'return [.pauseCapture]'
  replace macos/Sources/ContextCap/RecordingToggle.swift \
    'return [.startCapture, .startKeyLog]' 'return [.startCapture]'
}
r14() { # 6fb590b: 一時停止中もキー記録を「アクセシビリティ権限が必要」と出し、許可の案内を出す
  replace macos/Sources/ContextCap/RecordingToggle.swift \
    '        if captureState == .paused { return "一時停止中" }
' ''
  replace macos/Sources/ContextCap/RecordingToggle.swift \
    '!keyLogActive && captureState != .paused' '!keyLogActive'
}

ONLY=("$@")
FAILED=0
check R1 "98e9ba3 failed の画像を Retention が消す" r1 swift_test 'retentionKeepsImagesWhoseOCRFailed'
check R2 "163efe0 reconcile が failed を読み直さない" r2 swift_test 'reconcileRetriesFailedRows'
check R3 "163efe0 OCR が全滅しても自己再起動しない" r3 swift_test 'indexerReportsStuckForFreshFailuresOnly'
check R4 "65529c1 自己再起動の知らせが 1 回きり" r4 swift_test 'OCRStuckRelaunchPropertyTests'
check R5 "d60ef12 ペインの最上段の行がつながる" r5 swift_test 'piecesAcrossADividerAreNeverJoined'
check R6 "履歴より前 撮影時刻をファイル属性から読む" r6 swift_test 'CaptureFilePathPropertyTests'
check R7 "履歴より前 .gN 接尾辞を読まない" r7 swift_test 'captureDateComesFromThePathNotTheFileAttributes'
check R8 "履歴より前 黒いピクセルの割合で判定する" r8 swift_test 'darkModeTextIsNotUninformative'
check R9 "e1a0c4b skills.md の検索例が旧形式" r9 swift_test 'DocumentedSQLPropertyTests'
check R10 "2eb1c23 README の検索例が旧形式" r10 swift_test 'DocumentedSQLPropertyTests'
check R11 "0154f1f 時計の後の行を何時間後でも捨てる" r11 py_test 'alarm'
check R12 "82dce96 LP のルート始まりのパス" r12 py_test 'lp_paths'
check R13 "6fb590b 一時停止してもキー記録が止まらない" r13 swift_test 'pauseStopsKeyLoggingAndResumeRestartsIt'
check R14 "6fb590b 一時停止中に権限が必要と出して案内する" r14 swift_test 'pausedMenuSaysPausedAndDoesNotAskForPermission'

check A1 "a3a2269 Retention が上限ちょうどまでしか消さない" "patch_revert a3a2269" gradle_test 'app *RetentionBudgetProperty'
check A2 "aa80f10 failed・切れた行の画像を Retention が消す" "patch_revert aa80f10" gradle_test 'app *RetentionOcrGuardProperty'
check A3 "3ccd622 RemoteServer が合鍵なしで返す" "patch_revert 3ccd622-auth" gradle_test 'app *RemoteServerAuthProperty'
check A4 "3ccd622 RemoteServer が自端末からの接続を通す" "patch_revert 3ccd622-localpeer" gradle_test 'app *RemoteServerAuthProperty'
check A14 "3ccd622 RemoteServer が要求行とヘッダを上限なしで読む" "patch_revert 3ccd622-limits" gradle_test 'app *RemoteServerAuthProperty'
check A5 "7e1f719 同じ画像を二重に積む" "patch_revert 7e1f719" gradle_test 'app *OcrIndexerQueueProperty'
check A6 "1f84bc4 shutdown 後の execute で落ちる" "patch_revert 1f84bc4" gradle_test 'app *OcrIndexerQueueProperty'
check A7 "3f808a5 同じクラスの入れ替わりで前面を見失う" "patch_revert 3f808a5" gradle_test 'sub *ResumedActivitiesModelProperty'
check A8 "8d3bade 最後の RESUMED を前面とみなす" "patch_revert 8d3bade-nosplit" gradle_test 'sub *ResumedActivitiesModelProperty'
check A9 "447d825 StatsStore.rescan を全件パースに戻す" "patch_revert 447d825" gradle_test 'app *StatsStoreRescanProperty' pass
check A10 "履歴より前 オーバーレイで前面を上書きする" "patch_revert pre-initial-overlay" gradle_test 'app *OverlayPackagesProperty'
check A11 "履歴より前 黒いピクセルの割合で判定する" "patch_revert pre-initial-frameblackness" gradle_test 'app *FrameBlacknessProperty'
check A12 "履歴より前 撮影時刻を更新時刻から読む" "patch_revert pre-initial-path" gradle_test 'app *CaptureFilePathProperty'
check A13 "履歴より前 .gN 接尾辞を読まない" "patch_revert pre-initial-gN" gradle_test 'app *CaptureFilePathProperty'

git -C "$WT" reset -q --hard
exit $FAILED
