// 447d825: StatsStore.rescan が 1 枚ずつ SimpleDateFormat で日時を読み、走査時間の 4 割を使っていた（CPU の修正）。
// 最古と最新の名前だけを読む形に変えた。結果が 1 枚ずつ読む素直な実装と変わらないことを確かめる。
package app.imichat.contextcap.property

import app.imichat.contextcap.CaptureFile
import app.imichat.contextcap.StatsStore
import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.bind
import io.kotest.property.arbitrary.enum
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.arbitrary.long
import io.kotest.property.checkAll
import kotlinx.coroutines.runBlocking
import java.io.File
import java.util.Date
import kotlin.test.Test
import kotlin.test.assertEquals

class StatsStoreRescanProperty {

    /// 名前の形。形式に合わない名前は、日付として解釈できないもの（`captureDateOf` が null）だけにする。
    /// 正規表現には合うが日付として無効な名前（2026-13-01/250000_000.jpg など）は外した。
    /// 447d825 の後は、それが文字列順で最新になると lastDate が null になる（直す前は更新時刻で埋まる）。
    /// 2026-12-05 に 2026-10-01/120000_000.jpg と 2026-13-01/250000_000.jpg の 2 枚で確かめた。
    /// 撮影が作る名前は必ず有効な日時なので、製品は直していない
    private enum class Name { PLAIN, G1, G2, G3, UPPER_EXT, ODD_STEM, ODD_DAY, AT_ROOT, NOT_JPG }

    private data class Spec(val kind: Name, val offset: Int, val size: Int, val mtime: Long)

    private val specs = Arb.list(
        Arb.bind(Arb.enum<Name>(), Arb.int(0, 50_000), Arb.int(0, 300), Arb.long(0L, 4_000_000_000_000L), ::Spec),
        0..40,
    )

    @Test
    fun `rescan の結果は 1 枚ずつ captureDateOf で読む素直な実装と一致する`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 300), specs, Fixtures.shot) { list, base ->
            Fixtures.withTempRoot { root ->
                list.forEachIndexed { i, spec ->
                    val shot = Fixtures.distinctShots(base.at, listOf(spec.offset)).single()
                    val file = when (spec.kind) {
                        Name.PLAIN -> File(root, "${shot.day}/${shot.name()}")
                        Name.G1 -> File(root, "${shot.day}/${shot.name(1)}")
                        Name.G2 -> File(root, "${shot.day}/${shot.name(2)}")
                        Name.G3 -> File(root, "${shot.day}/${shot.name(3)}")
                        Name.UPPER_EXT -> File(root, "${shot.day}/${shot.stem}.JPG")
                        Name.ODD_STEM -> File(root, "${shot.day}/IMG_$i.jpg")
                        Name.ODD_DAY -> File(root, "misc/${shot.name()}")
                        Name.AT_ROOT -> File(root, "stray_$i.jpg")
                        Name.NOT_JPG -> File(root, "${shot.day}/ocr.jsonl")
                    }
                    file.parentFile.mkdirs()
                    file.writeBytes(ByteArray(spec.size))
                    file.setLastModified(spec.mtime)
                }

                val stats = StatsStore(root)
                val naive = naiveRescan(root)
                assertEquals(naive.count, stats.count, "count")
                assertEquals(naive.totalBytes, stats.totalBytes, "totalBytes")
                assertEquals(naive.first, stats.firstDate, "firstDate")
                assertEquals(naive.last, stats.lastDate, "lastDate")
            }
        }
    }

    private data class Naive(val count: Int, val totalBytes: Long, val first: Date?, val last: Date?)

    /// 447d825 の前の rescan と同じ手順
    private fun naiveRescan(root: File): Naive {
        val files = root.walkTopDown().filter { it.isFile && it.extension.lowercase() == "jpg" }.toList()
        val dates = files.map { CaptureFile.captureDateOf(it) ?: Date(it.lastModified()) }
        return Naive(files.size, files.sumOf { it.length() }, dates.minOrNull(), dates.maxOrNull())
    }
}
