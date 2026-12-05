// 初回コミットより前の設計判断（直す前のコードは git に無い。CLAUDE.md の「保存形式の契約」から起こした）:
// 撮影時刻はファイル属性ではなくパス（YYYY-MM-DD/HHmmss_SSS[.gN].jpg）から読む。再圧縮やコピーで
// ファイルが作り直されても、期間の集計と Retention の古い順が変わらないようにするため。
// あわせて .gN 接尾辞のパースを残す（既存のアーカイブに .g1 が 24,148 枚あり、読めないと撮影時刻と
// OCR の同一性の判定が変わる）。
package app.imichat.contextcap.property

import app.imichat.contextcap.CaptureFile
import app.imichat.contextcap.Retention
import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.bind
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.arbitrary.long
import io.kotest.property.checkAll
import kotlinx.coroutines.runBlocking
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class CaptureFilePathProperty {

    private data class Spec(val offset: Int, val gen: Int, val mtime: Long)

    private val specs = Arb.list(
        Arb.bind(Arb.int(0, 50_000), Arb.int(0, 3), Arb.long(0L, 4_000_000_000_000L), ::Spec),
        2..30,
    )

    @Test
    fun `captureDateOf はファイルの更新時刻に関係なくパスの日時を返す`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 300), specs, Fixtures.shot) { raw, base ->
            val unique = raw.distinctBy { it.offset }
            val shots = Fixtures.distinctShots(base.at, unique.map { it.offset })
            Fixtures.withTempRoot { root ->
                unique.zip(shots).forEach { (spec, shot) ->
                    val f = Fixtures.writeJpg(root, shot, 10, spec.gen)
                    f.setLastModified(spec.mtime)
                    assertEquals(shot.epochMillis, CaptureFile.captureDateOf(f)?.time, "${shot.day}/${f.name} mtime=${spec.mtime}")
                }
            }
        }
    }

    @Test
    fun `Retention はパスの日時の古い順に消す。更新時刻の順が逆でも変わらない`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 300), specs, Fixtures.shot, Arb.int(1, 99)) { raw, base, keepPercent ->
            val unique = raw.distinctBy { it.offset }
            val shots = Fixtures.distinctShots(base.at, unique.map { it.offset })
            Fixtures.withTempRoot { root ->
                val now = shots.maxOf { it.epochMillis } + 3_600_000L
                // 更新時刻は撮影時刻の逆順にする（新しく撮ったものほど古い更新時刻）。
                // どれも保持期間（14 日）の内側に置き、容量だけで消える形にする
                val byTime = unique.zip(shots).sortedBy { it.second.epochMillis }
                val files = byTime.mapIndexed { i, (spec, shot) ->
                    val f = Fixtures.writeJpg(root, shot, 100, spec.gen)
                    f.setLastModified(now - 60_000L - i * 60_000L)
                    Fixtures.markSecured(root, shot)
                    shot to f
                }
                val total = files.size * 100L
                val budget = (total * keepPercent / 100).coerceIn(1, total - 1)
                val target = budget / 10 * Retention.LOW_WATERMARK_TENTHS
                Retention(root, budgetBytes = budget, now = { now }).sweep()

                val deleted = files.filter { !it.second.isFile }.map { it.first.epochMillis }
                val kept = files.filter { it.second.isFile }.map { it.first.epochMillis }
                assertTrue(deleted.isNotEmpty(), "上限を超えているのに 1 枚も消えない（.gN の画像を OCR 済みと読めていない可能性）")
                // 全部 OCR 済みで 1 枚 100 バイトなので、target 以下になる最小の枚数だけ消える
                val expectedDeleted = ((total - target + 99) / 100).toInt()
                assertEquals(expectedDeleted, deleted.size, "消した枚数（total=$total budget=$budget target=$target）")
                val newestDeleted = deleted.max()
                assertTrue(kept.all { it > newestDeleted }, "パスの日時で古いものより新しいものを先に消した")
            }
        }
    }

    @Test
    fun `gN 接尾辞が付いた名前の基底名と撮影時刻は、接尾辞なしと同じ`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 1_000), Fixtures.shot, Arb.int(1, 3)) { shot, n ->
            val dir = File("/nonexistent-root", shot.day)
            val plain = File(dir, shot.name())
            val legacy = File(dir, shot.name(n))
            assertEquals(shot.stem, CaptureFile.baseNameOf(legacy), legacy.name)
            assertEquals(CaptureFile.baseNameOf(plain), CaptureFile.baseNameOf(legacy))
            val date = assertNotNull(CaptureFile.captureDateOf(legacy), legacy.name)
            assertEquals(shot.epochMillis, date.time)
            assertEquals(CaptureFile.captureDateOf(plain), date)
            assertEquals(n, CaptureFile.generationOf(legacy))
            assertEquals(0, CaptureFile.generationOf(plain))
        }
    }
}
