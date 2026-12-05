// blackouts.jsonl（macOS 側）と gaps.jsonl の不変条件。docs/invariants.md の L 節。
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

private final class InvRoot {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("inv-logs-\(UUID().uuidString)")
    init() { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    /// 日付ディレクトリ名 → その日のファイルの (t, state, reason) の列
    func lines(_ file: String) -> [String: [(t: String, state: String, reason: String?)]] {
        var out: [String: [(t: String, state: String, reason: String?)]] = [:]
        for day in (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] {
            guard let s = try? String(contentsOf: url.appendingPathComponent(day).appendingPathComponent(file),
                                      encoding: .utf8) else { continue }
            out[day] = s.split(separator: "\n").map { line in
                let obj = try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
                return (obj["t"] as! String, obj["state"] as! String, obj["reason"] as? String)
            }
        }
        return out
    }

    func states(_ file: String) -> [String: [String]] { lines(file).mapValues { $0.map(\.state) } }
}

/// 2026-10-10 00:00 JST（実行機の TZ は Asia/Tokyo を前提にしない。日付ディレクトリ名は CaptureFile で作る）
private let invStart = Date(timeIntervalSince1970: 1_791_558_000)
/// 実行機の TZ での invStart の日の 0 時。日をまたぐ試験はここから時刻を足す
private let invDay = Calendar.current.startOfDay(for: invStart)

/// 異常状態とそれを解く状態の組（gaps.jsonl の状態名）
private let gapPairs = [("sleep", "wake"), ("screens_off", "screens_on"),
                        ("locked", "unlocked"), ("capture_failed", "capture_ok")]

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

    /// L5（#37）: 日をまたいで画面ロックが続き、翌日最初の書き込みが解錠でも、翌日のファイルは
    /// 0 時の "carried over" の locked と capture_failed で始まる。直す前は capture_failed（解錠の時刻）、
    /// unlocked の 2 行で、locked が無かった
    @MainActor @Test func gapDayFileStartsWithCarriedStatesAtMidnight() throws {
        let root = InvRoot()
        let log = GapLog(root: root.url)
        let evening = invDay.addingTimeInterval(23 * 3600)        // 1 日目 23:00
        let morning = invDay.addingTimeInterval(33 * 3600)        // 2 日目 09:00
        log.record(.locked, at: evening)
        log.record(.captureFailed, at: evening.addingTimeInterval(5))
        // ロック中は撮影のたびに capture_failed が来る。続いている状態の繰り返しは書かない
        log.record(.captureFailed, at: evening.addingTimeInterval(10))
        log.record(.unlocked, at: morning)
        let day2 = try #require(root.lines(GapLog.fileName)[CaptureFile.dayDirName(morning)])
        let midnight = CaptureFile.timeStem(Calendar.current.startOfDay(for: morning))
        #expect(day2.map(\.state) == ["locked", "capture_failed", "unlocked"])
        #expect(day2.map(\.reason) == ["carried over", "carried over", nil])
        #expect(day2.map(\.t) == [midnight, midnight, CaptureFile.timeStem(morning)])
    }

    /// L5（#37）: 0 時をまたいだ最初の呼び出しが、続いている状態の繰り返し（撮影のたびの capture_failed）でも、
    /// その時点で 0 時の書き直しを書く。直す前は、繰り返しは書かずに戻るので、書き直しは解錠の時刻まで遅れた
    @MainActor @Test func gapCarryIsWrittenOnRepeatedFailureAfterMidnight() throws {
        let root = InvRoot()
        let log = GapLog(root: root.url)
        let evening = invDay.addingTimeInterval(23 * 3600 + 59 * 60)  // 1 日目 23:59
        let afterMidnight = invDay.addingTimeInterval(24 * 3600 + 3)  // 2 日目 00:00:03
        log.record(.locked, at: evening)
        log.record(.captureFailed, at: evening.addingTimeInterval(5))
        log.record(.captureFailed, at: afterMidnight)
        let day2 = try #require(root.lines(GapLog.fileName)[CaptureFile.dayDirName(afterMidnight)])
        let midnight = CaptureFile.timeStem(Calendar.current.startOfDay(for: afterMidnight))
        #expect(day2.map(\.state) == ["locked", "capture_failed"])
        #expect(day2.map(\.t) == [midnight, midnight])
    }

    /// L5 の残り（仕様の判断待ち）: 何も書かない日が丸 1 日あると、その日のファイルは作らない。
    /// 書き直しは次に書く日の 0 時に付く。この試験はいまの形を固定するだけ
    @MainActor @Test func gapSkippedDayHasNoFile() throws {
        let root = InvRoot()
        let log = GapLog(root: root.url)
        let day1 = invDay.addingTimeInterval(23 * 3600)        // 1 日目 23:00
        let day3 = invDay.addingTimeInterval(57 * 3600)        // 3 日目 09:00
        log.record(.locked, at: day1)
        log.record(.unlocked, at: day3)
        let byDay = root.lines(GapLog.fileName)
        #expect(byDay.keys.sorted() == [CaptureFile.dayDirName(day1), CaptureFile.dayDirName(day3)])
        let midnight = CaptureFile.timeStem(Calendar.current.startOfDay(for: day3))
        #expect(byDay[CaptureFile.dayDirName(day3)]?.map(\.state) == ["locked", "unlocked"])
        #expect(byDay[CaptureFile.dayDirName(day3)]?.first?.t == midnight)
    }

    /// L4（#41）: 書き込みに失敗したら状態を進めない。直す前は、screens_on の書き込みに失敗しても
    /// screens_off を解いたことにしたので、次の screens_off がもう一度書かれて 2 回続いた
    @MainActor @Test func gapStateDoesNotAdvanceWhenWriteFails() throws {
        let root = InvRoot()
        let log = GapLog(root: root.url)
        let t0 = invDay.addingTimeInterval(10 * 3600)
        log.record(.screensOff, at: t0)
        let file = root.url.appendingPathComponent(CaptureFile.dayDirName(t0)).appendingPathComponent(GapLog.fileName)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        log.record(.screensOn, at: t0.addingTimeInterval(60))      // 書けない
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        log.record(.screensOff, at: t0.addingTimeInterval(120))
        log.record(.screensOn, at: t0.addingTimeInterval(180))
        #expect(root.states(GapLog.fileName)[CaptureFile.dayDirName(t0)] == ["screens_off", "screens_on"])
    }

    /// L4 と L5（#37、#41）: 任意の状態の列と、任意の書き込みの失敗で、
    /// - 日のファイルを 1 つだけ読んでも、解く状態の前に必ずその異常状態がある（L5）
    /// - 書き直し（"carried over"）はファイルの先頭にだけあり、時刻はその日の 0 時
    /// - 書き直す状態は、前のファイルの終わりで続いていた状態とちょうど同じ
    /// - ファイルをつなげると、異常状態とそれを解く状態が交互（L4）
    @MainActor @Test func gapDayFilesAreSelfContainedEvenWhenWritesFail() async {
        let states: [GapLog.State] = [.sleep, .wake, .screensOff, .screensOn, .locked, .unlocked,
                                      .captureFailed, .captureOk, .appStart]
        let events = zip(Gen.int(in: 1...21_600), Gen.int(in: 0...(states.count - 1)).map { states[$0] },
                         Gen.bool(0.85)).array(of: 0...80)
        var runs = 0, carriedTotal = 0, failedTotal = 0
        await propertyCheck(count: 300, input: events) { events in
            runs += 1
            let root = InvRoot()
            var failing = false
            let log = GapLog(root: root.url) { line, url in
                failing ? false : JSONLWriter.append(line, to: url)
            }
            var t = invStart
            for (gap, state, writes) in events {
                t = t.addingTimeInterval(Double(gap))
                failing = !writes
                if failing { failedTotal += 1 }
                log.record(state, at: t)
            }
            let byDay = root.lines(GapLog.fileName)
            var openAtEnd = Set<String>()      // 前のファイルの終わりで続いていた異常状態
            for day in byDay.keys.sorted() {
                let lines = byDay[day]!
                // 書き直しは先頭にだけあり、その日の 0 時
                let carried = lines.prefix { $0.reason == "carried over" }
                #expect(!lines.dropFirst(carried.count).contains { $0.reason == "carried over" }, "\(day): \(lines)")
                let midnight = CaptureFile.timeStem(Calendar.current.startOfDay(
                    for: CaptureFile.captureDate(of: URL(fileURLWithPath: "/\(day)/000000_000.jpg"))!))
                #expect(carried.allSatisfy { $0.t == midnight }, "\(day): \(lines)")
                #expect(Set(carried.map(\.state)) == openAtEnd, "\(day): \(openAtEnd) → \(lines)")
                carriedTotal += carried.count
                // このファイルだけで、異常状態とそれを解く状態が交互（解く状態が先に来ない）
                var open = Set<String>()
                for line in lines {
                    if let pair = gapPairs.first(where: { $0.0 == line.state }) {
                        #expect(!open.contains(pair.0), "\(day): \(pair.0) が解かれずに 2 回出た: \(lines)")
                        open.insert(pair.0)
                    } else if let pair = gapPairs.first(where: { $0.1 == line.state }) {
                        #expect(open.contains(pair.0), "\(day): \(pair.1) の前に \(pair.0) が無い: \(lines)")
                        open.remove(pair.0)
                    }
                }
                openAtEnd = open
            }
        }
        #expect(carriedTotal > 0)
        #expect(failedTotal > 0)
        #expect(runs == 300)
    }
}
