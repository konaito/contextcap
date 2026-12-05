// 保存形式と FrameBlackness の、macOS 側だけで見る不変条件。docs/invariants.md の F 節と B 節。
// パスから撮影時刻を読む件と .gN 接尾辞の再発防止は cc-bugprop の範囲。
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

@Suite struct InvariantCaptureFileTests {

    /// 規約外の名前（root からの相対パス）。Android 側 `InvariantCaptureFileTest.NON_CANONICAL` と同じ並び
    static let nonCanonical = [
        "2026-1-5/120000_000.jpg",          // 桁の足りない日付
        "2026-01-05/120000_000x.jpg",       // 末尾に余分な文字
        "2026-01-05/120000_000.g4.jpg",     // 規約に無い世代
        "2026-01-05/120000_000.G1.jpg",     // 大文字の世代
        "2026-01-05/120000_000.jpg.tmp",    // 書き込み途中の一時ファイル
        "2026-01-05/12000_0000.jpg",        // 区切りの位置が違う
        "2026-01-05/120000_00.jpg",         // ミリ秒が 2 桁
        "2026-01-05/1200000_000.jpg",       // 時刻が 7 桁
        "2026-01-05/120000-000.jpg",        // 区切りの文字が違う
        "２０２６-01-05/120000_000.jpg",     // 全角の数字
        "2026-01-05/１20000_000.jpg",       // 全角の数字
        " 2026-01-05/120000_000.jpg",       // 先頭に空白
        "2026-01-05/ 120000_000.jpg",       // 基底名の先頭に空白
        "2026-13-05/120000_000.jpg",        // 13 月
        "2026-02-30/120000_000.jpg",        // 2 月 30 日
        "2026-01-05/240000_000.jpg",        // 24 時
        "2026-01-05/126000_000.jpg",        // 60 分
        "2026-01-05/120060_000.jpg",        // 60 秒
        "notadate/whatever.jpg",
    ]

    /// 規約どおりの名前。`.gN` は既存アーカイブに残る正規の変種
    static let canonical = [
        "2026-01-05/120000_000.jpg",
        "2026-01-05/120000_000.g1.jpg",
        "2026-01-05/120000_000.g2.jpg",
        "2026-01-05/120000_000.g3.jpg",
        "2024-02-29/000000_000.jpg",
        "2026-12-31/235959_999.jpg",
    ]

    /// F3（#36 で直した）: 規約外の名前は nil。Android 側と同じ表。
    /// 直す前は桁の足りない日付（2026-1-5）と全角の数字を受け付けた
    @Test func captureDateRejectsNonCanonicalNames() {
        for path in Self.nonCanonical {
            #expect(CaptureFile.captureDate(of: URL(fileURLWithPath: "/root/\(path)")) == nil, "\(path)")
        }
        for path in Self.canonical {
            let url = URL(fileURLWithPath: "/root/\(path)")
            let d = CaptureFile.captureDate(of: url)
            #expect(d != nil, "\(path)")
            if let d {
                #expect(CaptureFile.dayDirName(d) == url.deletingLastPathComponent().lastPathComponent, "\(path)")
                #expect(CaptureFile.timeStem(d) == CaptureFile.baseName(of: url), "\(path)")
            }
        }
    }

    /// F1（#35 の上書き）: 同じ基底名の画像（`.gN` を含む）が既にあれば、保存先はそれと別の空いている名前。
    /// 名前は規約どおりで、戻すと撮影時刻から 1 秒以内の時刻になる。Android 側と同じ形
    @Test func saveURLSkipsTakenNames() throws {
        let d = Date(timeIntervalSince1970: 1_767_582_000) // 2026-01-05 03:00:00Z
        for variant in [".jpg", ".g1.jpg", ".g2.jpg", ".g3.jpg"] {
            let tmp = TempDir()
            let dir = tmp.captures.appendingPathComponent(CaptureFile.dayDirName(d))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data([0]).write(to: dir.appendingPathComponent(CaptureFile.timeStem(d) + variant))
            let target = try #require(CaptureFile.saveURL(root: tmp.captures, date: d), "\(variant)")
            #expect(!FileManager.default.fileExists(atPath: target.path), "\(variant) → \(target.lastPathComponent)")
            #expect(CaptureFile.baseName(of: target) != CaptureFile.timeStem(d), "\(variant) → \(target.lastPathComponent)")
            let back = try #require(CaptureFile.captureDate(of: target), "\(target.lastPathComponent)")
            let ms = Int(((back.timeIntervalSince1970 - d.timeIntervalSince1970) * 1000).rounded())
            #expect((1...999).contains(ms), "\(variant) → \(target.lastPathComponent)")
        }
    }

    /// F1（#35 の上書き）: America/New_York の夏時間の終わり（2026-11-01）に 01:30 EDT と 01:30 EST、
    /// その 1 ms 後を撮っても、3 枚とも残る。TZ を変えるため別のプロセスで走らせる
    /// （CaptureFile の DateFormatter は最初に使ったときの TZ を持つ）
    @Test func dstFallBackKeepsEveryCapture() async {
        await #expect(processExitsWith: .success) {
            setenv("TZ", "America/New_York", 1)
            tzset()
            NSTimeZone.resetSystemTimeZone()
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("contextcap-dst-\(UUID().uuidString)")
            // exit は defer を走らせないので、抜ける前に自分で消す
            func finish(_ code: Int32) -> Never {
                try? fm.removeItem(at: root)
                exit(code)
            }
            let edt = Date(timeIntervalSince1970: 1_793_511_000) // 01:30 EDT = 05:30Z
            let est = edt.addingTimeInterval(3600)                 // 01:30 EST = 06:30Z
            // 前提: 2 つは同じ名前になる
            guard CaptureFile.dayDirName(edt) == CaptureFile.dayDirName(est),
                  CaptureFile.timeStem(edt) == CaptureFile.timeStem(est) else { finish(2) }
            let times = [edt, est, est.addingTimeInterval(0.001)]
            for d in times {
                guard let url = CaptureFile.saveURL(root: root, date: d),
                      !fm.fileExists(atPath: url.path) else { finish(3) }
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard (try? Data([0]).write(to: url)) != nil else { finish(4) }
            }
            let saved = (try? fm.subpathsOfDirectory(atPath: root.path))?.filter { $0.hasSuffix(".jpg") } ?? []
            finish(saved.count == times.count ? 0 : 5)
        }
    }

    /// B3（macOS、#42）: width × height が Int を超えても、検査の掛け算でトラップせず false。
    /// 以前は `1 << 32` 同士の掛け算で桁あふれのトラップが起き、プロセスが落ちた。
    /// 別のプロセスで走らせ、落ちずに false を返して終わることを見る（直す前はここで落ちる）。
    /// 呼び出し側は 160px 以下なので撮影の経路では起きない
    @Test func blacknessDoesNotTrapOnOverflowingSize() async {
        await #expect(processExitsWith: .success) {
            if FrameBlackness.isUninformative(pixels: [], width: 1 << 32, height: 1 << 32) { exit(1) }
            if FrameBlackness.isUninformative(pixels: [0], width: Int.max, height: 2) { exit(1) }
        }
    }

    /// B3（macOS、#42）: 積が Int を超える大きさを含む大きい大きさと短い配列で、false
    @Test func blacknessIsFalseForSizesBeyondThePixels() async {
        await propertyCheck(count: 500, input: Gen.int(in: 1...Int.max), Gen.int(in: 1...Int.max),
                            Gen.int(in: 0...64)) { w, h, n in
            let pixels = [UInt32](repeating: 0, count: n)
            let (area, overflow) = w.multipliedReportingOverflow(by: h)
            if overflow || area > n {
                #expect(!FrameBlackness.isUninformative(pixels: pixels, width: w, height: h), "w=\(w) h=\(h) n=\(n)")
            }
        }
    }
}
