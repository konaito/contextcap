// aa80f10: Retention の削除ガードが OcrLog.indexedStems（failed の行・途中で切れた行も含む）で、
// 文字が取れていない画像まで消していた。消すとその画面の記録が何も残らない。
// #40: 数値の欄で切れた行の後ろに次の行が改行なしで続くと、parseLine が 2 行を 1 件として読み、
// 切れた行の画像を「文字が確定した」とみなして消していた。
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
            Arb.boolean(),
        ) { raw, base, shuffleSeed, lastWithoutNewline, text, glueAfterTorn ->
            val unique = raw.distinctBy { it.offset }
            val shots = Fixtures.distinctShots(base.at, unique.map { it.offset })
            Fixtures.withTempRoot { root ->
                val files = unique.zip(shots).map { (image, shot) -> Fixtures.writeJpg(root, shot, image.size) }

                // 日ごとに、全画像の行を混ぜて書く（同じ stem に failed → ok のような複数行も入る）
                val rowsByDay = unique.zip(shots)
                    .flatMap { (image, shot) -> image.rows.map { row -> Triple(shot, row, image.cutSeed) } }
                    .shuffled(java.util.Random(shuffleSeed.toLong()))
                    .groupBy { it.first.day }
                // 切れた行に呑み込まれて読めない行。glueAfterTorn のとき、切れた行の後ろには
                // 次の行が改行なしで続く（書き込み中に落ち、再起動後に追記した形。#40）
                val swallowed = HashSet<Pair<String, Int>>()
                for ((day, rows) in rowsByDay) {
                    val lines = rows.map { (shot, row, cutSeed) -> line(shot.stem, row, cutSeed, text) }
                    val sb = StringBuilder()
                    lines.forEachIndexed { i, l ->
                        sb.append(l)
                        val torn = rows[i].second == Row.TRUNCATED
                        if (i > 0 && glueAfterTorn && rows[i - 1].second == Row.TRUNCATED) swallowed += day to i
                        // 切れた行が最後の行なら、改行なしで終わる（書き込み中に落ちた形）
                        val isLast = i == lines.lastIndex
                        val noNewline = torn && (if (isLast) lastWithoutNewline else glueAfterTorn)
                        if (!noNewline) sb.append('\n')
                    }
                    Fixtures.appendRaw(root, day, sb.toString())
                }
                // 画像ごとに、読める ok か empty の行があるか
                val securedStems = rowsByDay.flatMap { (day, rows) ->
                    rows.withIndex()
                        .filter { (i, r) -> (r.second == Row.OK || r.second == Row.EMPTY) && (day to i) !in swallowed }
                        .map { it.value.first.stem to day }
                }.toSet()

                // 上限を 1 バイトにして、全部を容量超過として消しにいかせる
                val now = shots.maxOf { it.epochMillis } + 3_600_000L
                val result = Retention(root, budgetBytes = 1, now = { now }).sweep()

                var expectedBlocked = 0
                unique.zip(files).forEachIndexed { index, (image, file) ->
                    val shot = shots[index]
                    val secured = (shot.stem to shot.day) in securedStems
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
