// 保存形式と FrameBlackness の、macOS 側だけで見る不変条件。docs/invariants.md の F 節と B 節。
// パスから撮影時刻を読む件と .gN 接尾辞の再発防止は cc-bugprop の範囲。
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

@Suite struct InvariantCaptureFileTests {

    /// F3 の反例（macOS）: 規約外の名前（桁の足りない日付と時刻）を nil にしない。
    /// 文書は「規約外の名前なら nil」。Kotlin 側も同じく受け付ける
    @Test func captureDateAcceptsNonCanonicalNames() {
        let odd = URL(fileURLWithPath: "/root/2026-1-5/120000_000.jpg")
        let d = CaptureFile.captureDate(of: odd)
        #expect(d != nil)
        if let d { #expect(CaptureFile.dayDirName(d) == "2026-01-05") }
    }

    /// F3（macOS）: 末尾に余分な文字がある名前は nil。Kotlin 側は受け付ける（2 実装の食い違い）
    @Test func captureDateRejectsTrailingCharacters() {
        #expect(CaptureFile.captureDate(of: URL(fileURLWithPath: "/root/2026-01-05/120000_000x.jpg")) == nil)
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
