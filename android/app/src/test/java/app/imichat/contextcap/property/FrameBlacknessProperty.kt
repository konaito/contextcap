// 初回コミットより前の設計判断（直す前のコードは git に無い。CLAUDE.md と FrameBlackness.kt の記述から起こした）:
// 黒いピクセルの割合で判定すると、真っ黒地に白文字のダークモード画面が DRM 保護画面と同じ形になり捨てられる。
// 格子に割って「セルごと真っ黒」を数え、黒セルが 85% 以上なら情報なしとする。
package app.imichat.contextcap.property

import app.imichat.contextcap.FrameBlackness
import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.int
import io.kotest.property.checkAll
import kotlinx.coroutines.runBlocking
import java.util.Random
import kotlin.math.ceil
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/// 縮小後の画像（長辺 160 px 程度、`CaptureService.BLACKNESS_MAX_PIXEL`）を合成して判定にかける。
/// 黒は輝度 16 以下のノイズ（JPEG のブロックノイズで 0 にならない）、明るい点は輝度 40 以上。
class FrameBlacknessProperty {

    @Test
    fun `上下の帯だけが写った黒画面は情報なし`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 500), Arb.int(40, 160), Arb.int(120, 320), Arb.int(0, Int.MAX_VALUE)) { w, h, seed ->
            val r = Random(seed.toLong())
            val px = noiseBlack(w, h, r)
            // 帯がかかるセルの行が、全体のセルの行の 15% 未満に収まる範囲で帯の高さを決める
            val cellRows = ceil(h / 8.0).toInt()
            val maxBandRows = ceil(cellRows * 0.15).toInt() - 1
            val topRows = if (maxBandRows > 0) r.nextInt(maxBandRows + 1) else 0
            val bottomRows = if (maxBandRows - topRows > 0) r.nextInt(maxBandRows - topRows + 1) else 0
            // 上の帯: 0 から (topRows-1)*8+1 〜 topRows*8 行
            val topHeight = if (topRows == 0) 0 else (topRows - 1) * 8 + 1 + r.nextInt(8)
            // 下の帯: 下から bottomRows 個のセルの行にかかる高さ
            val lastRowStart = (cellRows - 1) * 8
            val bottomStart = if (bottomRows == 0) h else {
                val firstCoveredRow = cellRows - bottomRows
                val cellTop = firstCoveredRow * 8
                val cellBottom = if (firstCoveredRow == cellRows - 1) h else cellTop + 8
                cellTop + r.nextInt(cellBottom - cellTop)
            }
            check(bottomStart >= topHeight && lastRowStart < h)
            fillBright(px, w, 0, topHeight, r)
            fillBright(px, w, bottomStart, h, r)
            assertTrue(
                FrameBlackness.isUninformative(px, w, h),
                "${w}x$h 上 $topHeight px 下 ${h - bottomStart} px（帯のセル行 $topRows+$bottomRows / $cellRows）",
            )
        }
    }

    @Test
    fun `暗い地に明るい文字が散ったダークモードの画面は情報あり`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 500), Arb.int(40, 160), Arb.int(120, 320), Arb.int(16, 100), Arb.int(0, Int.MAX_VALUE)) { w, h, percent, seed ->
            val r = Random(seed.toLong())
            val px = noiseBlack(w, h, r)
            val cellsX = ceil(w / 8.0).toInt()
            val cellsY = ceil(h / 8.0).toInt()
            val cells = cellsX * cellsY
            // 文字のあるセルを全体の 16〜100% 選び、各セルに 1〜3 点だけ明るい点を置く。
            // 明るいピクセルの割合は数 % なので、暗いピクセルの割合で見ると 9 割以上が黒い
            val lit = (0 until cells).shuffled(r).take(maxOf(ceil(cells * percent / 100.0).toInt(), ceil(cells * 0.16).toInt()))
            for (cell in lit) {
                val left = (cell % cellsX) * 8
                val top = (cell / cellsX) * 8
                val cw = minOf(8, w - left)
                val ch = minOf(8, h - top)
                repeat(1 + r.nextInt(3)) {
                    px[(top + r.nextInt(ch)) * w + left + r.nextInt(cw)] = bright(r)
                }
            }
            assertFalse(FrameBlackness.isUninformative(px, w, h), "${w}x$h 文字のあるセル ${lit.size}/$cells")
        }
    }

    private fun noiseBlack(w: Int, h: Int, r: Random) = IntArray(w * h) {
        val v = r.nextInt(17)
        argb(v, v, v)
    }

    private fun fillBright(px: IntArray, w: Int, fromRow: Int, toRow: Int, r: Random) {
        for (y in fromRow until toRow) for (x in 0 until w) px[y * w + x] = bright(r)
    }

    /// 輝度（BT.601）が 40 以上になる色
    private fun bright(r: Random): Int {
        while (true) {
            val c = argb(r.nextInt(256), r.nextInt(256), r.nextInt(256))
            if (luma(c) >= 40) return c
        }
    }

    private fun argb(red: Int, green: Int, blue: Int) = (0xFF shl 24) or (red shl 16) or (green shl 8) or blue

    private fun luma(argb: Int): Int {
        val red = (argb shr 16) and 0xFF
        val green = (argb shr 8) and 0xFF
        val blue = argb and 0xFF
        return (red * 299 + green * 587 + blue * 114) / 1000
    }

    /**
     * 直す前の判定の再現（記述から）: 暗いピクセル（輝度 16 以下）の割合が 85% 以上なら情報なし。
     * isUninformative と差し替えると、ダークモードの性質が落ちることを使い捨ての worktree で確かめた。
     */
    @Suppress("unused")
    private fun legacyDarkRatio(px: IntArray, w: Int, h: Int): Boolean =
        px.take(w * h).count { luma(it) <= 16 }.toDouble() / (w * h) >= 0.85
}
