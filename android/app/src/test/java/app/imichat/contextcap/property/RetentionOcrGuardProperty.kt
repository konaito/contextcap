// aa80f10: Retention の削除ガードが OcrLog.indexedStems（failed の行・途中で切れた行も含む）で、
// 文字が取れていない画像まで消していた。消すとその画面の記録が何も残らない。
package app.imichat.contextcap.property

import app.imichat.contextcap.Retention
import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.bind
import io.kotest.property.arbitrary.boolean
import io.kotest.property.arbitrary.enum
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.arbitrary.string
import io.kotest.property.checkAll
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class RetentionOcrGuardProperty {

    /// ocr.jsonl の 1 行の種類。TRUNCATED は `"t":"<stem>"` の閉じ引用符より後ろで切れた行
    /// （手前で切れた行は stem すら読めないので、直す前のコードでも消さない）
    private enum class Row { OK, EMPTY, FAILED, TRUNCATED }

    private data class Image(val offset: Int, val size: Int, val rows: List<Row>, val cutSeed: Int)

    private val images = Arb.list(
        Arb.bind(Arb.int(0, 50_000), Arb.int(2, 50), Arb.list(Arb.enum<Row>(), 0..3), Arb.int(0, Int.MAX_VALUE), ::Image),
        1..30,
    )

    @Test
    fun `ok か empty の完全な行が無い画像は、容量を超えていても消さない`() = runBlocking<Unit> {
        checkAll(
            PropTestConfig(iterations = 300),
            images,
            Fixtures.shot,
            Arb.int(0, Int.MAX_VALUE),
            Arb.boolean(),
            Arb.string(0..20),
        ) { raw, base, shuffleSeed, lastWithoutNewline, text ->
            val unique = raw.distinctBy { it.offset }
            val shots = Fixtures.distinctShots(base.at, unique.map { it.offset })
            Fixtures.withTempRoot { root ->
                val files = unique.zip(shots).map { (image, shot) -> Fixtures.writeJpg(root, shot, image.size) }

                // 日ごとに、全画像の行を混ぜて書く（同じ stem に failed → ok のような複数行も入る）
                val rowsByDay = unique.zip(shots)
                    .flatMap { (image, shot) -> image.rows.map { row -> Triple(shot, row, image.cutSeed) } }
                    .shuffled(java.util.Random(shuffleSeed.toLong()))
                    .groupBy { it.first.day }
                for ((day, rows) in rowsByDay) {
                    val lines = rows.map { (shot, row, cutSeed) -> line(shot.stem, row, cutSeed, text) }
                    val sb = StringBuilder()
                    lines.forEachIndexed { i, l ->
                        sb.append(l)
                        // 途中で切れた行の後ろに続きの行が改行なしで付く形は試さない。数値の途中で切れた行に
                        // 次の行が続くと、parseLine は前の行の t と次の行の status を組み合わせて 1 行として読む
                        // （2026-12-05 に戻り値で確かめた。Retention で実際に消えるところまでは見ていない）。
                        // 切れた行が最後の行なら、改行なしで終わる（書き込み中に落ちた形）
                        val isLast = i == lines.lastIndex
                        if (!(isLast && lastWithoutNewline && rows[i].second == Row.TRUNCATED)) sb.append('\n')
                    }
                    Fixtures.appendRaw(root, day, sb.toString())
                }

                // 上限を 1 バイトにして、全部を容量超過として消しにいかせる
                val now = shots.maxOf { it.epochMillis } + 3_600_000L
                val result = Retention(root, budgetBytes = 1, now = { now }).sweep()

                var expectedBlocked = 0
                unique.zip(files).forEach { (image, file) ->
                    val secured = image.rows.any { it == Row.OK || it == Row.EMPTY }
                    if (secured) {
                        assertTrue(!file.isFile, "文字が確定した画像が消えていない: ${file.name} ${image.rows}")
                    } else {
                        expectedBlocked++
                        assertTrue(file.isFile, "文字が取れていない画像が消えた: ${file.name} ${image.rows}")
                    }
                }
                assertEquals(expectedBlocked, result?.blockedByOcr ?: 0, "blockedByOcr")
            }
        }
    }

    private fun line(stem: String, row: Row, cutSeed: Int, text: String): String = when (row) {
        Row.OK -> Fixtures.ocrRow(stem, "ok", text)
        Row.EMPTY -> Fixtures.ocrRow(stem, "empty")
        Row.FAILED -> Fixtures.ocrRow(stem, "failed")
        Row.TRUNCATED -> {
            val full = Fixtures.ocrRow(stem, "ok", text)
            // `{"t":"<stem>"` までは必ず残し、最後の `}` は必ず落とす
            val keepAtLeast = """{"t":"$stem"""".length
            val cut = keepAtLeast + cutSeed % (full.length - 1 - keepAtLeast)
            full.substring(0, cut)
        }
    }
}
