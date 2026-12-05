package app.imichat.contextcap

import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.bind
import io.kotest.property.arbitrary.boolean
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.checkAll
import java.io.File
import java.nio.file.Files
import java.util.Date
import java.util.TimeZone
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/// Retention.sweep の事後条件（docs/invariants.md の R 節）。
/// 未 OCR・failed を消さない件の再発防止は cc-bugprop の範囲。ここでは削除の順序と、
/// sweep が終わった後の状態（残った OCR 済みの画像が何を満たすか）を確かめる。
class InvariantRetentionTest {
    private val original = TimeZone.getDefault()

    @AfterTest
    fun restore() = TimeZone.setDefault(original)

    private data class Shot(val dayOffset: Int, val secondOfDay: Int, val size: Int, val secured: Boolean)

    private val shots = Arb.bind(
        Arb.int(0, 20), Arb.int(0, 86_399), Arb.int(1, 1_000), Arb.boolean(),
    ) { d, s, size, secured -> Shot(d, s, size, secured) }

    /// 2026-10-10 12:00 JST
    private val now = 1_791_601_200_000L

    @Test
    fun `R1 R2 R3 R4 削除は OCR 済みの古い順で、残りは保持期間内かつ上限以下`() = property {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))
        checkAll(
            PropTestConfig(iterations = 400),
            Arb.list(shots, 0..40), Arb.int(1, 14), Arb.int(0, 120),
        ) { list, days, budgetPercent ->
            val root = Files.createTempDirectory("inv-retention").toFile()
            try {
                // 名前（=撮影時刻）が重ならないようにまとめる
                val byFile = LinkedHashMap<File, Shot>()
                for (shot in list) {
                    val t = Date(now - shot.dayOffset * 86_400_000L - shot.secondOfDay * 1_000L)
                    val dir = File(root, CaptureFile.dayDirName(t)).apply { mkdirs() }
                    val file = File(dir, CaptureFile.timeStem(t) + ".jpg")
                    if (file in byFile) continue
                    file.writeBytes(ByteArray(shot.size))
                    byFile[file] = shot
                    if (shot.secured) {
                        OcrLog.append(dir, OcrLog.Entry(CaptureFile.timeStem(t), 0, 1, 1, 1, 1, 1, "ok", "x"))
                    }
                    File(dir, "apps.jsonl").writeText("{}\n")
                }
                val totalBefore = byFile.keys.sumOf { it.length() }
                val budget = totalBefore * budgetPercent / 100
                val sizeLimit = if (totalBefore > budget) budget / 10 * Retention.LOW_WATERMARK_TENTHS else budget
                val cutoff = now - days * 86_400_000L

                val result = Retention(root, budget, days, { now }).sweep()

                val deleted = byFile.keys.filter { !it.exists() }
                val remaining = byFile.keys.filter { it.exists() }
                val time = { f: File -> CaptureFile.captureDateOf(f)!!.time }
                // R1: 消したのは OCR 済みだけ
                assertTrue(deleted.all { byFile.getValue(it).secured })
                // R4: jpg 以外は消さない
                assertTrue(byFile.keys.map { File(it.parentFile, "apps.jsonl") }.all { it.exists() })
                assertEquals(deleted.size, result?.deleted ?: 0)
                assertEquals(deleted.sumOf { byFile.getValue(it).size.toLong() }, result?.freedBytes ?: 0L)
                // R2: OCR 済みが残っているなら、それらは保持期間内で、合計は上限以下
                val remainingSecured = remaining.filter { byFile.getValue(it).secured }
                if (remainingSecured.isNotEmpty()) {
                    assertTrue(remainingSecured.all { time(it) >= cutoff })
                    assertTrue(remaining.sumOf { it.length() } <= sizeLimit)
                }
                // R3: 残った OCR 済みのどれも、消した画像より古くない
                val newestDeleted = deleted.maxOfOrNull(time)
                if (newestDeleted != null) assertTrue(remainingSecured.all { time(it) >= newestDeleted })
            } finally {
                root.deleteRecursively()
            }
        }
    }

    /// R5（モデルの証明は scripts/invariants/proofs.py）: 下げる先は上限を超えず、負にもならない
    @Test
    fun `R5 下げる先は 0 以上で上限以下`() = property {
        checkAll(PropTestConfig(iterations = 10_000), Arb.int(0, Int.MAX_VALUE)) { gb ->
            val budget = gb.toLong() * 1_000L
            val target = budget / 10 * Retention.LOW_WATERMARK_TENTHS
            assertTrue(target in 0..budget)
        }
    }
}
