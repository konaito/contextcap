// 過去の不具合: スリープ復帰後に Vision が壊れて OCR が全滅したときの自己再起動（macOS）
//
// 163efe0（PR #13）: 撮影直後の OCR が失敗し続けても何もしなかった。プロセスを起動し直すまで
//   全件 failed になり、4 日で 16,698 枚の文字が欠けた。OCRFailureStreak と onStuck を足した。
// 65529c1（PR #19、#18）: 知らせが「しきい値に達した 1 回だけ」だったので、1 時間の制限で
//   見送られた後は二度と再起動せず、2 時間 OCR が止まった。しきい値の倍数ごとに知らせる。
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

@Suite struct OCRStuckRelaunchPropertyTests {

    /// 65529c1: record が true を返すのは、続けての失敗数がしきい値の正の倍数になったときだけで、
    /// そのときは必ず返す。成功が 1 件入れば数え直す
    @Test func streakFiresOnEveryMultipleOfThreshold() async {
        await propertyCheck(count: 300, input: Gen.int(in: 1...12), Gen.bool(0.85).array(of: 0...120)) { threshold, outcomes in
            var streak = OCRFailureStreak(threshold: threshold)
            var run = 0
            for (i, failed) in outcomes.enumerated() {
                run = failed ? run + 1 : 0
                let expected = run > 0 && run % threshold == 0
                #expect(streak.record(failed: failed) == expected,
                        "threshold=\(threshold) index=\(i) run=\(run)")
            }
        }
    }

    /// 163efe0・65529c1: 撮影直後の分が N 枚続けて失敗したら、onStuck は N / 10 回呼ばれる。
    /// 起動時に拾った backlog の失敗は数えない（壊れた画像が溜まっているだけで再起動しないように）
    @Test func indexerReportsStuckForFreshFailuresOnly() async {
        await propertyCheck(count: 25, input: Gen.int(in: 0...35), Gen.int(in: 0...25)) { freshCount, backlogCount in
            let tmp = TempDir()
            let now = Date()
            // backlog: reconcile で拾われる、まだ DB に行の無い画像
            for i in 0..<backlogCount {
                writeCapture(root: tmp.captures, date: now.addingTimeInterval(-3600 - Double(i) * 1.5),
                             bytes: undecodableJPEG)
            }
            let indexer = OCRIndexer(databaseURL: tmp.database)
            let stuck = Counter()
            indexer.onStuck = { stuck.increment() }
            indexer.reconcile(root: tmp.captures)
            waitForOCRQueue(indexer)
            #expect(stuck.value == 0, "backlog の失敗 \(backlogCount) 件で onStuck が \(stuck.value) 回")

            let freshRoot = tmp.url.appendingPathComponent("fresh")
            for i in 0..<freshCount {
                indexer.enqueue(writeCapture(root: freshRoot, date: now.addingTimeInterval(Double(i) * 1.5),
                                             bytes: undecodableJPEG))
            }
            waitForOCRQueue(indexer)
            #expect(stuck.value == freshCount / OCRIndexer.stuckThreshold,
                    "撮影直後の失敗 \(freshCount) 件で onStuck が \(stuck.value) 回")
        }
    }
}
