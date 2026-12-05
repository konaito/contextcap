package app.imichat.contextcap

import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.intArray
import io.kotest.property.checkAll
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/// FrameBlackness の不変条件（docs/invariants.md の B 節）。
/// ダークモードを誤判定しない件の再発防止は cc-bugprop の範囲。
class InvariantFrameBlacknessTest {

    /// B1（全数）: 1 画素の画面は「輝度 ≤ 16」のときだけ情報なし。2^24 色すべてと alpha 4 通りで確かめる。
    /// 1 画素は 1 セルなので、判定は luma だけで決まる。luma の値域が 0..255 で、
    /// 整数の掛け算が Int を超えないことも、この列挙が仕様の式（Long で計算）と一致することで分かる
    @Test
    fun `B1 1 画素なら輝度 16 以下のときだけ情報なし（全色）`() {
        val px = IntArray(1)
        for (alpha in intArrayOf(0x00, 0x01, 0x80, 0xFF)) {
            for (rgb in 0 until (1 shl 24)) {
                px[0] = (alpha shl 24) or rgb
                val r = (rgb shr 16) and 0xFF
                val g = (rgb shr 8) and 0xFF
                val b = rgb and 0xFF
                val luma = (r * 299L + g * 587L + b * 114L) / 1000L
                if (FrameBlackness.isUninformative(px, 1, 1) != (luma <= 16)) {
                    throw AssertionError("rgb=%06x alpha=%02x".format(rgb, alpha))
                }
            }
        }
    }

    /// B2: 画素を暗くしても（各チャンネルを下げても）「情報なし」は「情報あり」に変わらない
    @Test
    fun `B2 暗くする向きに単調`() = invariantProperty {
        var flipped = 0
        checkAll(
            PropTestConfig(iterations = 2_000),
            Arb.int(1, 40), Arb.int(1, 40), Arb.int(0, Int.MAX_VALUE),
        ) { w, h, seed ->
            val rnd = java.util.Random(seed.toLong())
            // 暗い画面に明るい点を少し散らす（判定の境目の近くを狙う）
            val pixels = IntArray(w * h) { if (rnd.nextInt(100) < 3) rnd.nextInt() else rnd.nextInt(18) * 0x010101 }
            val darker = IntArray(pixels.size) { i ->
                val p = pixels[i]
                val f = rnd.nextInt(101)
                val r = ((p shr 16) and 0xFF) * f / 100
                val g = ((p shr 8) and 0xFF) * f / 100
                val b = (p and 0xFF) * f / 100
                (p and 0xFF000000.toInt()) or (r shl 16) or (g shl 8) or b
            }
            val before = FrameBlackness.isUninformative(pixels, w, h)
            val after = FrameBlackness.isUninformative(darker, w, h)
            if (!before && after) flipped++
            assertTrue(!before || after)
        }
        // 暗くして「情報なし」に変わる例にも届いていること
        assertTrue(flipped > 0)
    }

    /// B3: 足りない配列や負の大きさでは例外を出さず false（ただし下の反例を参照）
    @Test
    fun `B3 大きさが合わない入力は false`() = invariantProperty {
        checkAll(PropTestConfig(iterations = 2_000), Arb.int(-5, 50), Arb.int(-5, 50), Arb.intArray(Arb.int(0, 100), Arb.int())) { w, h, px ->
            if (w <= 0 || h <= 0 || px.size < w * h) assertEquals(false, FrameBlackness.isUninformative(px, w, h))
        }
    }

    /// B3（#42）: width × height が Int を超えても、桁あふれで検査をすり抜けず false。
    /// 以前は `65_536 * 65_536` が 0 になって検査を通り、配列の外を読んで
    /// ArrayIndexOutOfBoundsException を投げた。呼び出し側（CaptureService）は 160px 以下に
    /// 縮めてから渡すので、撮影の経路では起きない
    @Test
    fun `B3 width × height が Int を超えても例外を出さず false`() {
        assertEquals(0, 65_536 * 65_536)
        assertEquals(false, FrameBlackness.isUninformative(IntArray(0), 65_536, 65_536))
        assertEquals(false, FrameBlackness.isUninformative(IntArray(1), Int.MAX_VALUE, 2))
    }

    /// B3（#42）: 大きい大きさ（積が Int を超えるものを含む）と短い配列で、例外を出さず false
    @Test
    fun `B3 積が Int を超える大きさでも false`() = invariantProperty {
        var overflowed = 0
        checkAll(
            PropTestConfig(iterations = 2_000),
            Arb.int(1, Int.MAX_VALUE),
            Arb.int(1, Int.MAX_VALUE),
            Arb.intArray(Arb.int(0, 64), Arb.int()),
        ) { w, h, px ->
            if (w.toLong() * h > px.size) {
                if (w.toLong() * h > Int.MAX_VALUE) overflowed++
                assertEquals(false, FrameBlackness.isUninformative(px, w, h))
            }
        }
        assertTrue(overflowed > 1_000, "積が Int を超えた例: $overflowed")
    }
}
