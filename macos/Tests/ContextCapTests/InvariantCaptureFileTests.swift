// 保存形式と FrameBlackness の、macOS 側だけで見る不変条件。docs/invariants.md の F 節と B 節。
// パスから撮影時刻を読む件と .gN 接尾辞の再発防止は cc-bugprop の範囲。
import Foundation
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

    /// B3 の反例（macOS）: width × height が Int を超えると、検査の掛け算で桁あふれのトラップが起き、
    /// プロセスが落ちる。Kotlin 側は配列の外を読んで例外。呼び出し側は 160px 以下なので撮影の経路では起きない
    @Test func blacknessTrapsOnOverflowingSize() async {
        await #expect(processExitsWith: .failure) {
            _ = FrameBlackness.isUninformative(pixels: [], width: 1 << 32, height: 1 << 32)
        }
    }
}
