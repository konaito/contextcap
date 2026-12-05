// 過去の不具合（初回コミットより前に直したもの。直す前のコードは git に無い）
//
// 黒いピクセルの割合で「情報のない画面（DRM 保護・消灯直前）」を判定すると、黒地に白文字の
// ダークモード画面も 9 割以上が黒いので同じ形になり、保存されずに捨てられる。
// 格子に割って「セルごと真っ黒」を数え、閾値 85% にした（FrameBlackness.swift の説明）。
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

private func gray(_ v: UInt32) -> UInt32 { 0xFF00_0000 | (v << 16) | (v << 8) | v }

@Suite struct FrameBlacknessPropertyTests {

    /// 保護画面: ほぼ黒（輝度 16 以下のむら）で、上下にステータスバーとナビゲーションバー
    /// （高さの 4% 以下）だけが写る。これは情報なしと判定する
    @Test func protectedScreenWithSystemBarsIsUninformative() async {
        await propertyCheck(count: 60, input: Gen.int(in: 200...400), Gen.int(in: 400...800),
                            Gen.int(in: 0...4), Gen.int(in: 0...4), Gen.int(in: 0...1_000_000)) { w, h, topPct, bottomPct, seed in
            var rng = SplitMix(seed: UInt64(seed))
            let top = h * topPct / 100, bottom = h * bottomPct / 100
            var pixels = [UInt32](repeating: 0, count: w * h)
            for y in 0..<h {
                let bar = y < top || y >= h - bottom
                for x in 0..<w {
                    pixels[y * w + x] = bar ? gray(UInt32(rng.next() % 256)) : gray(UInt32(rng.next() % 17))
                }
            }
            #expect(FrameBlackness.isUninformative(pixels: pixels, width: w, height: h),
                    "w=\(w) h=\(h) top=\(top) bottom=\(bottom)")
        }
    }

    /// ダークモード: 黒い地に明るい文字が全面に散る。ピクセルの 9 割以上が黒くても、情報なしにしない
    @Test func darkModeTextIsNotUninformative() async {
        await propertyCheck(count: 60, input: Gen.int(in: 200...400), Gen.int(in: 400...800),
                            Gen.int(in: 10...16), Gen.int(in: 2...7), Gen.int(in: 0...1_000_000)) { w, h, pitch, step, seed in
            var rng = SplitMix(seed: UInt64(seed))
            var pixels = [UInt32](repeating: 0, count: w * h)
            for i in pixels.indices { pixels[i] = gray(UInt32(rng.next() % 17)) }
            // 文字の行: pitch ごとに 1 行、幅の 6 割以上に step ごとに明るい点
            let x0 = Int(rng.next() % UInt64(w / 5)), x1 = w - Int(rng.next() % UInt64(w / 5))
            var bright = 0
            for y in stride(from: Int(rng.next() % UInt64(pitch)), to: h, by: pitch) {
                for x in stride(from: x0, to: x1, by: step) {
                    pixels[y * w + x] = gray(UInt32(180 + rng.next() % 76))
                    bright += 1
                }
            }
            // 前提の確認: 黒いピクセルの割合だけ見ると保護画面と同じ（9 割以上が黒）
            #expect(Double(bright) / Double(w * h) < 0.1)
            #expect(!FrameBlackness.isUninformative(pixels: pixels, width: w, height: h),
                    "w=\(w) h=\(h) pitch=\(pitch) step=\(step)")
        }
    }
}

/// 画素を埋めるための小さな擬似乱数（種は PropertyBased の生成から受け取るので再現できる）
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
