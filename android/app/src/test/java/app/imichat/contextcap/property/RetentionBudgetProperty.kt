// a3a2269: 容量超過の Retention が上限ちょうどまでしか消さず、次の 1 枚でまた超えて
// 撮影のたびに全走査が積まれ続けた（43,519 枚で 1 回約 33 秒、CPU 1 コアの 8 割）。
package app.imichat.contextcap.property

import app.imichat.contextcap.Retention
import app.imichat.contextcap.StatsStore
import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.bind
import io.kotest.property.arbitrary.boolean
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.checkAll
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class RetentionBudgetProperty {

    /// 1 枚分の生成値。ファイルの時刻は offset から作り、互いに重ならない
    private data class Spec(val offset: Int, val size: Int, val secured: Boolean)

    private val specs = Arb.list(
        Arb.bind(Arb.int(0, 50_000), Arb.int(1, 40), Arb.boolean(), ::Spec),
        1..60,
    )

    /// 上限は合計の 40〜99%。1 枚は 1〜40 バイトなので、合計が大きいときは budget − target
    /// （上限の 10%）が 1 枚より大きくなり、上限ちょうどで止める実装との差が出る
    @Test
    fun `上限を超えたら targetBytes まで下げる。下げきれないのは未 OCR が残るときだけ`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 300), specs, Arb.int(40, 99), Fixtures.shot) { raw, budgetPercent, base ->
            val unique = raw.distinctBy { it.offset }
            val shots = Fixtures.distinctShots(base.at, unique.map { it.offset })
            Fixtures.withTempRoot { root ->
                val files = unique.zip(shots).map { (spec, shot) ->
                    val f = Fixtures.writeJpg(root, shot, spec.size)
                    if (spec.secured) Fixtures.markSecured(root, shot)
                    Triple(f, spec, shot)
                }
                val total = files.sumOf { it.second.size.toLong() }
                val budget = (total * budgetPercent / 100).coerceAtLeast(1)
                if (total <= budget) return@withTempRoot
                val target = budget / 10 * Retention.LOW_WATERMARK_TENTHS
                // 保持期間では消えない時刻に固定する（最新の撮影の 1 時間後）
                val now = shots.maxOf { it.epochMillis } + 3_600_000L

                val stats = StatsStore(root)
                val result = Retention(root, budgetBytes = budget, now = { now }).sweep()

                val remaining = files.filter { it.first.exists() }
                val remainingBytes = remaining.sumOf { it.second.size.toLong() }
                val deleted = files.filterNot { it.first.exists() }

                // 文字が確定していない画像は消さない
                assertTrue(deleted.all { it.second.secured }, "未 OCR の画像が消えた: ${deleted.filterNot { it.second.secured }}")

                if (remainingBytes > target) {
                    // targetBytes まで下がらないのは、消せるもの（OCR 済み）を消し尽くしたときだけ
                    assertTrue(
                        remaining.none { it.second.secured },
                        "target=$target まで下げられるのに残した: remaining=$remainingBytes budget=$budget total=$total",
                    )
                    assertTrue((result?.blockedByOcr ?: 0) > 0, "下げきれないのに blockedByOcr が 0")
                }
                val securedBytes = files.filter { it.second.secured }.sumOf { it.second.size.toLong() }
                if (securedBytes >= total - target) {
                    assertTrue(remainingBytes <= target, "OCR 済みが足りるのに target=$target を超えて残った: $remainingBytes")
                }

                // 古い順に消す: 消した画像は、残った OCR 済みの画像のどれよりも古い
                val oldestKeptSecured = remaining.filter { it.second.secured }.minOfOrNull { it.third.epochMillis }
                if (oldestKeptSecured != null) {
                    assertTrue(deleted.all { it.third.epochMillis < oldestKeptSecured }, "新しいほうを先に消した")
                }

                // 差し引きは数え直しと一致する
                stats.recordDeletion(result?.deleted ?: 0, result?.freedBytes ?: 0)
                val rescanned = StatsStore(root)
                assertEquals(rescanned.count, stats.count, "recordDeletion 後の count")
                assertEquals(rescanned.totalBytes, stats.totalBytes, "recordDeletion 後の totalBytes")
                assertEquals(deleted.size, result?.deleted ?: 0)
                assertEquals(deleted.sumOf { it.second.size.toLong() }, result?.freedBytes ?: 0)
            }
        }
    }
}
