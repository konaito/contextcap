// blackouts.jsonl（macOS 側）と gaps.jsonl の不変条件。docs/invariants.md の L 節。
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

private final class InvRoot {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("inv-logs-\(UUID().uuidString)")
    init() { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    /// 日付ディレクトリ名 → その日のファイルの (state, reason) の列
    func lines(_ file: String) -> [String: [(state: String, reason: String?)]] {
        var out: [String: [(state: String, reason: String?)]] = [:]
        for day in (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] {
            guard let s = try? String(contentsOf: url.appendingPathComponent(day).appendingPathComponent(file),
                                      encoding: .utf8) else { continue }
            out[day] = s.split(separator: "\n").map { line in
                let obj = try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
                return (obj["state"] as! String, obj["reason"] as? String)
            }
        }
        return out
    }

    func states(_ file: String) -> [String: [String]] { lines(file).mapValues { $0.map(\.state) } }
}

/// 2026-10-10 00:00 JST（実行機の TZ は Asia/Tokyo を前提にしない。日付ディレクトリ名は CaptureFile で作る）
private let invStart = Date(timeIntervalSince1970: 1_791_558_000)

@Suite struct InvariantLogTests {

    /// L1（macOS）: 撮影時刻が進む限り、1 日のファイルの中で start と end は交互（Kotlin 側と同じ性質）
    @Test func blackoutStatesAlternatePerDay() async {
        let frames = zip(Gen.int(in: 1...21_600), Gen.bool).array(of: 0...60)
        var runs = 0
        await propertyCheck(count: 300, input: frames) { frames in
            runs += 1
            let root = InvRoot()
            let log = BlackoutLog()
            var t = invStart
            for (gap, black) in frames {
                t = t.addingTimeInterval(Double(gap))
                let dir = root.url.appendingPathComponent(CaptureFile.dayDirName(t))
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                log.record(dayDir: dir, date: t, stem: CaptureFile.timeStem(t), uninformative: black)
            }
            for (day, states) in root.states(BlackoutLog.fileName) {
                #expect(zip(states, states.dropFirst()).allSatisfy { $0 != $1 }, "\(day): \(states)")
            }
        }
        #expect(runs == 300)
    }

    /// L4: 1 つの GapLog の中では、異常状態 X とそれを解く状態は日をまたいでも交互に出る
    /// （X が 2 回続かず、解く状態が X より先に出ない）
    @MainActor @Test func gapStatesAlternateWithinOneProcess() async {
        let states: [GapLog.State] = [.sleep, .wake, .screensOff, .screensOn, .locked, .unlocked,
                                      .captureFailed, .captureOk, .appStart]
        var carriedTotal = 0
        let events = zip(Gen.int(in: 1...21_600), Gen.int(in: 0...(states.count - 1)).map { states[$0] }).array(of: 0...60)
        var runs = 0
        await propertyCheck(count: 300, input: events) { events in
            runs += 1
            let root = InvRoot()
            let log = GapLog(root: root.url)
            var t = invStart
            var written: [(Date, String)] = []
            for (gap, state) in events {
                t = t.addingTimeInterval(Double(gap))
                log.record(state, at: t)
                written.append((t, state.rawValue))
            }
            // ファイルを日付順・行順につなげる。"carried over" は前の日から続く状態の書き直し
            let byDay = root.lines(GapLog.fileName)
            let all = byDay.keys.sorted().flatMap { byDay[$0]! }
            var carriedSeen = 0
            for (gap, resolve) in [("sleep", "wake"), ("screens_off", "screens_on"),
                                   ("locked", "unlocked"), ("capture_failed", "capture_ok")] {
                var open = false
                for line in all where line.state == gap || line.state == resolve {
                    if line.reason == "carried over" {
                        // 書き直しは、続いている状態についてだけ
                        #expect(line.state == gap && open, "\(all)")
                        carriedSeen += 1
                    } else if line.state == gap {
                        #expect(!open, "\(gap) が解かれずに 2 回出た: \(all)")
                        open = true
                    } else {
                        #expect(open, "\(resolve) が \(gap) より先に出た: \(all)")
                        open = false
                    }
                }
            }
            _ = written
            carriedTotal += carriedSeen
        }
        // 日をまたいだ書き直しの分岐にも届いていること
        #expect(carriedTotal > 0)
        #expect(runs == 300)
    }

    /// L5 の反例: 「日ごとのファイルだけ見れば区間が復元できる」（GapLog の文書）が成り立たない。
    /// 日をまたいで画面ロックが続き、翌日最初の書き込みが解錠だと、翌日のファイルは unlocked で始まる。
    /// 同時に続いていた capture_failed は、0 時ではなく解錠の時刻に "carried over" として書かれる
    @MainActor @Test func gapDayFileIsNotSelfContained() throws {
        let root = InvRoot()
        let log = GapLog(root: root.url)
        let evening = invStart.addingTimeInterval(23 * 3600)        // 10-10 23:00 JST
        let morning = invStart.addingTimeInterval(33 * 3600)        // 10-11 09:00 JST
        log.record(.locked, at: evening)
        log.record(.captureFailed, at: evening.addingTimeInterval(5))
        log.record(.unlocked, at: morning)
        let day2 = root.states(GapLog.fileName)[CaptureFile.dayDirName(morning)]
        #expect(day2 == ["capture_failed", "unlocked"])
        let raw = try String(contentsOf: root.url.appendingPathComponent(CaptureFile.dayDirName(morning))
            .appendingPathComponent(GapLog.fileName), encoding: .utf8)
        #expect(raw.contains("\"t\":\"\(CaptureFile.timeStem(morning))\""))
    }
}
